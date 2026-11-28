import AppKit
import SidekickCore
import SwiftUI

enum OllamaStatus: Equatable {
    case unknown
    case ok(String)
    case down(String)
}

/// Chat state, the running agent task, approvals and history.
@MainActor
final class AssistantModel: ObservableObject {
    @Published var conversation = Conversation()
    @Published var isRunning = false
    @Published var status = ""
    @Published var step = 0
    @Published var streamingText = ""
    @Published var pendingApproval: ApprovalRequest?
    @Published var isCapturing = false
    @Published var ollama: OllamaStatus = .unknown
    @Published var models: [LocalModel] = []
    @Published var history: [Conversation] = []

    let settings: AppSettings
    let store = ConversationStore()
    var host: InteractionHost
    /// Called when Sidekick needs the user (an approval is waiting).
    var onNeedsAttention: (() -> Void)?
    /// Companion hooks: show where each action happens, and speak the result when a run ends.
    var beforeTool: ((String, ToolArgs) async -> Void)?
    var afterTool: ((String, ToolArgs, Bool) -> Void)?
    var onRunFinished: ((String, StopReason) -> Void)?

    private var task: Task<Void, Never>?
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var agent: Agent?
    private var toolItemIDs: [UUID: UUID] = [:]
    private var pendingToolNames: Set<String>?
    private var pendingHistoryLimit: Int?

    init(settings: AppSettings, host: InteractionHost) {
        self.settings = settings
        self.host = host
        if let latest = store.list().first, Date().timeIntervalSince(latest.updated) < 3600 { conversation = latest }
    }

    // MARK: Ollama

    func refreshModels() async {
        guard let client = try? OllamaClient() else { return }
        do {
            let v = try await client.version()
            models = try await client.localModels()
            ollama = .ok(v)
            if !models.contains(where: { $0.name == settings.model }), let first = models.first(where: { $0.name.hasPrefix("qwen3:4b") }) ?? models.first {
                settings.model = first.name
            }
        } catch {
            ollama = .down(error.localizedDescription)
        }
    }

    // MARK: Running tasks

    func send(_ raw: String, toolNames: Set<String>? = nil, historyLimit: Int? = nil) {
        pendingToolNames = toolNames
        pendingHistoryLimit = historyLimit
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        if conversation.items.isEmpty { conversation.title = String(text.prefix(48)) }
        conversation.items.append(ChatItem(kind: .user, text: text))
        conversation.messages.append(.user(text))
        isRunning = true
        step = 0
        status = "Thinking…"
        streamingText = ""

        task = Task { [weak self] in
            guard let self else { return }
            let agent: Agent
            do { agent = try self.makeAgent() } catch {
                self.finish(error: error.localizedDescription)
                return
            }
            let result = await agent.run(history: self.conversation.messages)
            self.commitStreaming()
            self.conversation.messages += result.newMessages
            switch result.reason {
            case .finished:
                if !result.finalText.isEmpty, self.conversation.items.last?.kind != .assistant || self.conversation.items.last?.text != result.finalText {
                    self.conversation.items.append(ChatItem(kind: .assistant, text: result.finalText))
                }
            case .cancelled:
                self.conversation.items.append(ChatItem(kind: .info, text: "Stopped."))
            case .stepLimit:
                self.conversation.items.append(ChatItem(kind: .assistant, text: result.finalText))
            case .error:
                self.conversation.items.append(ChatItem(kind: .error, text: result.finalText, isError: true))
                await self.refreshModels()
            }
            if self.settings.keepLoaded == .afterTask { await agent.client.unload(model: agent.config.model) }
            self.finish(error: nil)
            self.onRunFinished?(result.finalText, result.reason)
        }
    }

    private func makeAgent() throws -> Agent {
        var config = AgentConfig(model: settings.model)
        config.think = settings.think
        config.maxSteps = settings.maxSteps
        config.keepAlive = settings.keepLoaded.ollamaValue
        config.askForLowRisk = settings.askForLowRisk
        config.autopilot = settings.autopilot
        config.toolNames = pendingToolNames
        if let limit = pendingHistoryLimit { config.historyLimit = limit }
        let context = ToolContext(sandbox: PathSandbox(rootPaths: settings.approvedFolders), host: host)
        let agent: Agent
        if let existing = self.agent {
            agent = existing
            agent.config = config
            agent.context = context
        } else {
            agent = Agent(client: try OllamaClient(), config: config, context: context)
            self.agent = agent
        }
        agent.model = brainModel(client: agent.client)
        agent.onEvent = { [weak self] e in self?.handle(e) }
        agent.approve = { [weak self] req in await self?.askApproval(req) ?? false }
        agent.beforeTool = { [weak self] name, args in await self?.beforeTool?(name, args) }
        agent.afterTool = { [weak self] name, args, ok in self?.afterTool?(name, args, ok) }
        return agent
    }

    /// Gemini (free tier) first when chosen and a key is saved, the local model as automatic backup.
    /// Fast free providers first (Groq, Mistral, OpenRouter, each while it has room), then Gemini, then local.
    func brainModel(client: OllamaClient) -> AgentModel {
        let local = OllamaAgentModel(client: client)
        var slow: AgentModel = local
        if settings.brain == .gemini, let key = KeychainStore.get(.gemini) {
            slow = FallbackAgentModel(primary: GeminiAgentModel(client: GeminiClient(apiKey: key, model: settings.geminiModel)), backup: local)
        }
        let fast = settings.fastProviders()
        return fast.isEmpty ? slow : RoutedAgentModel(fast: fast, fallback: slow)
    }

    /// A fresh agent for a background task card (its own history, same tools and safety rules).
    func makeBackgroundAgent() -> Agent? {
        guard let client = try? OllamaClient() else { return nil }
        var config = AgentConfig(model: settings.model)
        config.maxSteps = max(settings.maxSteps, 20)
        config.keepAlive = settings.keepLoaded.ollamaValue
        config.askForLowRisk = settings.askForLowRisk
        config.autopilot = settings.autopilot
        if settings.brain == .gemini, KeychainStore.has(.gemini) || !settings.fastProviders().isEmpty {
            // Cloud context is large: keep more history and longer tool output.
            config.numCtx = 32_000
            config.maxToolOutputChars = 8000
        }
        let agent = Agent(client: client, config: config,
                          context: ToolContext(sandbox: PathSandbox(rootPaths: settings.approvedFolders), host: host),
                          model: brainModel(client: client))
        return agent
    }

    private func handle(_ e: AgentEvent) {
        switch e {
        case .modelStep(let n):
            commitStreaming()
            step = n
            status = n == 1 ? "Thinking…" : "Planning next step…"
        case .textDelta(let t):
            streamingText += t
            status = "Writing…"
        case .thinkingDelta:
            status = "Reasoning…"
        case .toolStarted(let id, let name, let summary, _):
            commitStreaming()
            let item = ChatItem(kind: .tool, text: summary, detail: nil)
            toolItemIDs[id] = item.id
            conversation.items.append(item)
            status = name == "read_screen" ? "Reading the screen…" : summary + "…"
        case .toolFinished(let id, let output, let isError):
            if let itemID = toolItemIDs.removeValue(forKey: id), let i = conversation.items.firstIndex(where: { $0.id == itemID }) {
                conversation.items[i].detail = output
                conversation.items[i].isError = isError
            }
            status = "Checking the result…"
        case .toolDenied(_, _, let summary):
            conversation.items.append(ChatItem(kind: .denied, text: summary))
        case .usage:
            break
        }
    }

    /// Text the model wrote before deciding to call a tool becomes its own bubble.
    private func commitStreaming() {
        let t = streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { conversation.items.append(ChatItem(kind: .assistant, text: t)) }
        streamingText = ""
    }

    private func finish(error: String?) {
        if let error { conversation.items.append(ChatItem(kind: .error, text: error, isError: true)) }
        isRunning = false
        status = ""
        pendingApproval = nil
        task = nil
        conversation.updated = Date()
        try? store.save(conversation)
    }

    private func askApproval(_ req: ApprovalRequest) async -> Bool {
        status = "Waiting for your approval…"
        pendingApproval = req
        onNeedsAttention?()
        let ok = await withCheckedContinuation { c in approvalContinuation = c }
        pendingApproval = nil
        if ok { status = req.summary + "…" }
        return ok
    }

    func respondToApproval(_ allow: Bool) {
        approvalContinuation?.resume(returning: allow)
        approvalContinuation = nil
    }

    /// Emergency stop: cancels the model request and any tool mid-way, and denies a pending approval.
    func stop() {
        guard isRunning else { return }
        respondToApproval(false)
        task?.cancel()
        status = "Stopping…"
    }

    /// Voice-guidance turns show up in the chat panel and give the agent context for follow-ups.
    func recordVoiceTurn(user: String, assistant: String, pointedAt: [String]) {
        if conversation.items.isEmpty { conversation.title = String(user.prefix(48)) }
        conversation.items.append(ChatItem(kind: .user, text: user, detail: "voice"))
        if !pointedAt.isEmpty { conversation.items.append(ChatItem(kind: .tool, text: "Pointed at " + pointedAt.joined(separator: ", "), detail: "")) }
        conversation.items.append(ChatItem(kind: .assistant, text: assistant))
        conversation.messages.append(.user(user))
        conversation.messages.append(ChatMessage(role: "assistant", content: assistant))
        conversation.updated = Date()
        try? store.save(conversation)
    }

    // MARK: History

    func newChat() {
        guard !isRunning else { return }
        if !conversation.items.isEmpty { try? store.save(conversation) }
        conversation = Conversation()
    }

    func loadHistory() { history = store.list() }

    func open(_ c: Conversation) {
        guard !isRunning else { return }
        if !conversation.items.isEmpty { try? store.save(conversation) }
        conversation = c
    }

    func delete(_ c: Conversation) {
        store.delete(c.id)
        if conversation.id == c.id { conversation = Conversation() }
        loadHistory()
    }
}
