import Foundation

/// One model turn for `Agent`: given the conversation and the tools on offer, return the assistant's message
/// (text and/or tool calls). Lets the same loop, approvals and safety rules drive a local or a cloud model.
@MainActor
public protocol AgentModel: AnyObject {
    var displayName: String { get }
    func step(system: String, history: [ChatMessage], tools: [ToolSchema], config: AgentConfig,
              onText: @escaping (String) -> Void) async throws -> ChatMessage
}

/// The local model through Ollama.
@MainActor
public final class OllamaAgentModel: AgentModel {
    public let client: OllamaClient
    private var infoCache: [String: OllamaClient.ModelInfo] = [:]

    public init(client: OllamaClient) { self.client = client }

    public var displayName: String { "local model" }

    public func step(system: String, history: [ChatMessage], tools: [ToolSchema], config: AgentConfig,
                     onText: @escaping (String) -> Void) async throws -> ChatMessage {
        let info = try await modelInfo(config.model)
        // Thinking-only models must be sent think=true, or their reasoning leaks into the reply text.
        let think: Bool? = !info.supportsThinking ? nil
            : (info.thinkingValues.contains(config.think) ? config.think : info.thinkingValues.first)
        var raw = "", shown = "", thinking = ""
        var calls: [ToolCall] = []
        let stream = client.streamChat(.init(
            // Always the local context size (a cloud-sized window would make Ollama reload and overflow RAM),
            // with history re-trimmed to fit it.
            model: config.model,
            messages: [.system(system)] + Agent.trim(history, limit: config.historyLimit, charBudget: OllamaClient.contextLength * 2)
                .map { m in var m = m; m.images = []; return m },
            tools: info.supportsTools ? tools : [], think: think, keepAlive: config.keepAlive,
            numCtx: OllamaClient.contextLength, temperature: config.temperature))
        for try await chunk in stream {
            guard let m = chunk.message else { continue }
            if !m.content.isEmpty {
                raw += m.content
                let visible = Agent.stripThinking(raw)
                if visible.count > shown.count, visible.hasPrefix(shown) { onText(String(visible.dropFirst(shown.count))) }
                shown = visible
            }
            if let t = m.thinking { thinking += t }
            if let tc = m.toolCalls { calls += tc }
        }
        return ChatMessage(role: "assistant", content: Agent.stripThinking(raw).trimmingCharacters(in: .whitespacesAndNewlines),
                           thinking: thinking.isEmpty ? nil : thinking, toolCalls: calls.isEmpty ? nil : calls)
    }

    private func modelInfo(_ model: String) async throws -> OllamaClient.ModelInfo {
        if let cached = infoCache[model] { return cached }
        let info = try await client.modelInfo(model)
        infoCache[model] = info
        return info
    }
}
