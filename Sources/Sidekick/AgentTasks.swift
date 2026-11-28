import AppKit
import Combine
import SidekickCore
import SwiftUI

/// One background job ("Sidekick agent, find me…"), shown in the top-right hub. Runs on Claude Code
/// (`ClaudeAgentRun`) when Claude is the brain, otherwise on Sidekick's own agent loop.
@MainActor
final class AgentTask: ObservableObject, Identifiable {
    enum Status: Equatable { case running, needsApproval, done, failed, stopped }

    let id = UUID()
    @Published var title: String
    @Published var status: Status = .running
    @Published var steps: [String] = []
    @Published var result = ""
    @Published var pendingApproval: ApprovalRequest?
    @Published var brainName = ""
    /// What it's doing right now, as a live caption ("Opening Google Chrome").
    @Published var now = ""
    @Published var finishedAt: Date?
    /// The tool it's using now and the file it touches ("Edit", "Notch.swift").
    @Published var tool = ""
    @Published var file = ""
    /// Lines the agent has added and removed so far.
    @Published var linesAdded = 0
    @Published var linesRemoved = 0
    let started = Date()
    /// Which provider handled each model step (for the self-test log).
    var routes: [String] = []
    var messages: [ChatMessage] = []
    private var job: Task<Void, Never>?
    private var approval: CheckedContinuation<Bool, Never>?
    private let agent: Agent?
    private let claude: ClaudeAgentRun?
    private var gateID: String?
    var onFinished: ((AgentTask) -> Void)?
    var onNeedsApproval: ((AgentTask) -> Void)?
    var beforeTool: ((String, ToolArgs) async -> Void)?
    var afterTool: ((String, ToolArgs, Bool) -> Void)?

    init(title: String, claude: ClaudeAgentRun) {
        self.title = title
        self.agent = nil
        self.claude = claude
        brainName = "Claude Code"
        claude.onCaption = { [weak self] line in
            guard let self, line != self.now, !(line == "Working on it" && !self.steps.isEmpty) else { return }
            self.now = line
            if self.steps.last != line { self.steps.append(line) }
        }
        claude.onTool = { [weak self] use in
            guard let self else { return }
            self.tool = use.name
            if let f = use.file { self.file = f }
            self.linesAdded += use.added
            self.linesRemoved += use.removed
        }
        claude.onApproval = { [weak self] ask in
            guard let self else { return }
            self.gateID = ask.id
            self.pendingApproval = ApprovalRequest(toolName: "Bash", summary: ask.detail, risk: .high, reason: ask.question)
            self.status = .needsApproval
            self.onNeedsApproval?(self)
        }
        claude.onFinish = { [weak self] text, ok in
            guard let self else { return }
            self.result = text
            self.pendingApproval = nil
            self.status = self.status == .stopped ? .stopped : (ok ? .done : .failed)
            self.now = ok ? "Done" : "Stopped"
            self.finishedAt = Date()
            self.messages.append(ChatMessage(role: "assistant", content: text))
            self.onFinished?(self)
        }
    }

    init(title: String, agent: Agent) {
        self.title = title
        self.agent = agent
        self.claude = nil
        brainName = agent.model.displayName
        agent.onEvent = { [weak self] e in
            guard let self else { return }
            switch e {
            case .toolStarted(_, _, let summary, _): self.steps.append(summary); self.now = summary
            case .toolDenied(_, _, let summary): self.steps.append("Not allowed: " + summary)
            default: break
            }
            self.brainName = agent.model.displayName
            if let routed = agent.model as? RoutedAgentModel, case .modelStep = e { self.routes.append(routed.lastRoute) }
        }
        agent.approve = { [weak self] req in await self?.ask(req) ?? false }
        agent.beforeTool = { [weak self] name, args in await self?.beforeTool?(name, args) }
        agent.afterTool = { [weak self] name, args, ok in self?.afterTool?(name, args, ok) }
    }

    func send(_ text: String) {
        guard !isActive else { return }
        messages.append(.user(text))
        status = .running
        result = ""
        finishedAt = nil
        now = "Starting"
        if let claude { claude.run(text); return }
        guard let agent else { return }
        job = Task { [weak self] in
            guard let self else { return }
            let r = await agent.run(history: self.messages)
            self.messages += r.newMessages
            self.result = r.finalText
            self.status = r.reason == .finished || r.reason == .stepLimit ? .done : (r.reason == .cancelled ? .stopped : .failed)
            self.now = self.status == .done ? "Done" : "Stopped"
            self.finishedAt = Date()
            self.job = nil
            self.onFinished?(self)
        }
    }

    private func ask(_ req: ApprovalRequest) async -> Bool {
        pendingApproval = req
        status = .needsApproval
        let ok = await withCheckedContinuation { approval = $0 }
        pendingApproval = nil
        status = .running
        return ok
    }

    func answer(_ allow: Bool) {
        if let claude, let id = gateID {
            claude.answer(id, allow: allow)
            gateID = nil
            pendingApproval = nil
            if status == .needsApproval { status = .running }
        }
        approval?.resume(returning: allow)
        approval = nil
    }

    func stop() {
        if isActive { status = .stopped }
        answer(false)
        job?.cancel()
        claude?.stop()
    }

    var isActive: Bool { job != nil || claude?.isRunning == true }
    /// The provider that handled the latest model step.
    var lastRoute: String { agent.map { ($0.model as? RoutedAgentModel)?.lastRoute ?? $0.model.displayName } ?? brainName }
}

@MainActor
final class AgentTaskManager: ObservableObject {
    @Published private(set) var tasks: [AgentTask] = []
    /// Card frames in screen coordinates (AppKit), used to route a voice follow-up to the card under the mouse.
    var cardFrames: [UUID: CGRect] = [:]
    var makeAgent: (() -> Agent?)?
    /// A Claude Code agent when Claude is the brain (nil otherwise).
    var makeClaude: (() -> ClaudeAgentRun?)?
    var onFinished: ((AgentTask) -> Void)?
    var onNeedsApproval: ((AgentTask) -> Void)?
    var beforeTool: ((String, ToolArgs) async -> Void)?
    var afterTool: ((String, ToolArgs, Bool) -> Void)?
    lazy var hub = HubPanel(manager: self)
    private var watching: [UUID: AnyCancellable] = [:]

    @discardableResult
    func start(_ request: String) -> AgentTask? {
        let title = request.count > 70 ? String(request.prefix(68)) + "…" : request
        let name = title.prefix(1).uppercased() + title.dropFirst()
        let task: AgentTask
        if let claude = makeClaude?() { task = AgentTask(title: name, claude: claude) }
        else if let agent = makeAgent?() { task = AgentTask(title: name, agent: agent) }
        else { return nil }
        task.onFinished = { [weak self] t in self?.onFinished?(t) }
        task.onNeedsApproval = { [weak self] t in self?.onNeedsApproval?(t) }
        task.beforeTool = { [weak self] n, a in await self?.beforeTool?(n, a) }
        task.afterTool = { [weak self] n, a, ok in self?.afterTool?(n, a, ok) }
        // A task's caption, question or result changes the hub (and whether it shows).
        watching[task.id] = task.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            DispatchQueue.main.async { self?.hub.refresh() }
        }
        tasks.insert(task, at: 0)
        if tasks.count > 4 { tasks.removeLast(tasks.count - 4) }
        hub.refresh()
        task.send(request)
        return task
    }

    func remove(_ task: AgentTask) {
        task.stop()
        tasks.removeAll { $0.id == task.id }
        cardFrames[task.id] = nil
        watching[task.id] = nil
        hub.refresh()
    }

    func stopAll() { tasks.forEach { $0.stop() } }

    /// Plain summary of every agent (status, last steps, result) for the conversation brain.
    func statusSummary() -> String? {
        guard !tasks.isEmpty else { return nil }
        return tasks.map { t in
            let status: String
            switch t.status {
            case .running: status = "still working"
            case .needsApproval: status = "waiting for the user to approve: \(t.pendingApproval?.summary ?? "an action")"
            case .done: status = "finished"
            case .failed: status = "failed"
            case .stopped: status = "stopped by the user"
            }
            var line = "- \"\(t.title)\": \(status). Steps taken: \(t.steps.isEmpty ? "none yet" : t.steps.suffix(4).joined(separator: "; "))."
            if !t.result.isEmpty { line += " Result: \(t.result.prefix(300))" }
            return line
        }.joined(separator: "\n")
    }

    /// The task shown in the hub under the mouse, if any (hold the talk key over the hub to follow up by voice).
    func taskUnderMouse() -> AgentTask? {
        guard hub.mouseInside() else { return nil }
        return tasks.first { !$0.isActive } ?? tasks.first
    }

}

