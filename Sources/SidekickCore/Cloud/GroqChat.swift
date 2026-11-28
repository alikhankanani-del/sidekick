import Foundation

/// A fast free-tier provider with an OpenAI-compatible chat API (Groq, Mistral, OpenRouter).
public struct ChatProvider: Sendable, Equatable {
    public var id: String
    public var name: String
    public var baseURL: String
    public var model: String
    /// What each image costs against the provider's token budget (Groq counts a flat 2,048).
    public var tokensPerImage: Int
    /// Images per request Sidekick sends (one keeps a turn inside small per-minute budgets).
    public var maxImages: Int
    /// Groq's reasoning models need `reasoning_effort: none` for instant replies; others reject it.
    public var noReasoningParam: Bool

    public static func groq(model: String = "qwen/qwen3.8-27b") -> ChatProvider {
        ChatProvider(id: "groq", name: "Groq", baseURL: "https://api.groq.com/openai/v1", model: model,
                     tokensPerImage: 2048, maxImages: 1, noReasoningParam: true)
    }
    public static func mistral(model: String = "mistral-small-latest") -> ChatProvider {
        ChatProvider(id: "mistral", name: "Mistral", baseURL: "https://api.mistral.ai/v1", model: model,
                     tokensPerImage: 1600, maxImages: 1, noReasoningParam: false)
    }
    public static func openRouter(model: String = "google/gemma-4-26b-a4b-it:free") -> ChatProvider {
        ChatProvider(id: "openrouter", name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", model: model,
                     tokensPerImage: 1000, maxImages: 1, noReasoningParam: false)
    }
}

/// Talk and agent replies on a fast free tier, streamed (talk) or in one piece with tool calls (agents).
/// Each reply's rate-limit headers go into `RateBudget`, so Sidekick can pass a turn to the next provider
/// *before* this one would refuse it.
public struct OpenAIChatClient: Sendable {
    public let apiKey: String
    public var provider: ChatProvider
    public var model: String { provider.model }

    /// Short spoken replies never need more; it also keeps the request's token reservation small.
    public static let maxOutputTokens = 350

    public init(apiKey: String, provider: ChatProvider) {
        self.apiKey = apiKey
        self.provider = provider
    }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 90
        return URLSession(configuration: cfg)
    }()

    /// Models that rejected `reasoning_effort: none` (remembered for this run of the app).
    nonisolated(unsafe) static var effortRefused = Set<String>()

    /// Rough token count for a request, the way providers budget it (text at ~3.5 characters a token).
    public func estimateTokens(system: String, messages: [ChatMessage], tools: [ToolSchema] = [], output: Int = maxOutputTokens) -> Int {
        Self.estimateTokens(system: system, messages: messages, tools: tools, provider: provider, output: output)
    }

    public static func estimateTokens(system: String, messages: [ChatMessage], tools: [ToolSchema] = [],
                                      provider: ChatProvider = .groq(), output: Int = maxOutputTokens) -> Int {
        let toolChars = tools.reduce(0) { $0 + $1.function.description.count + $1.function.parameters.description.count + 40 }
        let chars = system.count + toolChars + messages.reduce(0) { $0 + $1.content.count + 60 * ($1.toolCalls?.count ?? 0) }
        let images = messages.reduce(0) { $0 + min($1.images.count, provider.maxImages) }
        return chars * 2 / 7 + images * provider.tokensPerImage + output
    }

    /// OpenAI-style messages. Tool calls get ids (`c<message><n>`) and each tool result answers the next
    /// unanswered call, which is how the shared history (no ids of its own) maps onto this format.
    static func wireMessages(system: String, messages: [ChatMessage], maxImages: Int) -> [[String: Any]] {
        var out: [[String: Any]] = [["role": "system", "content": system]]
        var pending: [(id: String, name: String)] = []
        for (i, m) in messages.enumerated() {
            switch m.role {
            case "user":
                pending = []
                if m.images.isEmpty {
                    out.append(["role": "user", "content": m.content])
                } else {
                    var parts: [[String: Any]] = [["type": "text", "text": m.content]]
                    for img in m.images.prefix(maxImages) {
                        parts.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(img.base64EncodedString())"]])
                    }
                    out.append(["role": "user", "content": parts])
                }
            case "assistant":
                var msg: [String: Any] = ["role": "assistant", "content": m.content]
                if let calls = m.toolCalls, !calls.isEmpty {
                    // Nine letters and digits: the strictest format any provider asks for (Mistral).
                    let ids = calls.indices.map { String(format: "c%04d%04d", i % 10000, $0 % 10000) }
                    msg["tool_calls"] = zip(ids, calls).map { id, c -> [String: Any] in
                        let args = (try? JSONEncoder().encode(JSONValue.object(c.function.arguments))).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                        return ["id": id, "type": "function", "function": ["name": c.function.name, "arguments": args]]
                    }
                    pending = zip(ids, calls).map { ($0, $1.function.name) }
                }
                out.append(msg)
            case "tool":
                // A result with no call to answer would be rejected; send it as plain context instead.
                if pending.isEmpty {
                    out.append(["role": "user", "content": "(Result of \(m.toolName ?? "a tool"))\n\(m.content)"])
                } else {
                    let call = pending.removeFirst()
                    out.append(["role": "tool", "tool_call_id": call.id, "name": call.name, "content": m.content])
                }
            default: continue
            }
        }
        return out
    }

    static func body(provider: ChatProvider, system: String, messages: [ChatMessage], tools: [ToolSchema] = [],
                     temperature: Double, noReasoning: Bool, stream: Bool, maxTokens: Int = maxOutputTokens) throws -> Data {
        var b: [String: Any] = ["model": provider.model, "messages": wireMessages(system: system, messages: messages, maxImages: provider.maxImages),
                                "stream": stream, "temperature": temperature, "max_tokens": maxTokens]
        if !tools.isEmpty {
            b["tools"] = try tools.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
        }
        // Instruct mode on Groq's reasoning models: no thinking, so the first words arrive at once.
        if provider.noReasoningParam { b[noReasoning ? "reasoning_effort" : "reasoning_format"] = noReasoning ? "none" : "hidden" }
        return try JSONSerialization.data(withJSONObject: b)
    }

    private func send(_ makeBody: (Bool) throws -> Data) async throws -> URLSession.AsyncBytes {
        guard !apiKey.isEmpty else { throw CloudError.missingKey(provider.name) }
        var noReasoning = provider.noReasoningParam && !Self.effortRefused.contains(provider.model)
        for _ in 0..<2 {
            var req = URLRequest(url: URL(string: provider.baseURL + "/chat/completions")!)
            req.httpMethod = "POST"
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if provider.id == "openrouter" { req.setValue("Sidekick", forHTTPHeaderField: "X-Title") }
            req.httpBody = try makeBody(noReasoning)
            let (bytes, resp): (URLSession.AsyncBytes, URLResponse)
            do { (bytes, resp) = try await Self.session.bytes(for: req) } catch let e as URLError {
                if e.code == .cancelled { throw CancellationError() }
                throw CloudError.network(e.localizedDescription)
            }
            let http = resp as? HTTPURLResponse
            if let http { await RateBudget.shared.update(provider.id, from: http) }
            let status = http?.statusCode ?? 0
            if status == 200 { return bytes }
            var text = ""
            for try await line in bytes.lines { text += line }
            if status == 400, noReasoning, text.contains("reasoning") {
                Self.effortRefused.insert(provider.model)
                noReasoning = false
                continue
            }
            throw Self.error(status: status, body: text, provider: provider.name)
        }
        throw CloudError.http(400, "\(provider.name) refused the request.")
    }

    /// Streams text deltas. Throws `CloudError.rateLimited` when over the free limit.
    public func stream(system: String, messages: [ChatMessage], temperature: Double = 0.6) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let bytes = try await send { nr in
                        try Self.body(provider: provider, system: system, messages: messages, temperature: temperature, noReasoning: nr, stream: true)
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if json == "[DONE]" { break }
                        guard let data = json.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        if let err = obj["error"] as? [String: Any] { throw Self.error(status: 0, body: "\(err["message"] ?? err)", provider: provider.name) }
                        if let choices = obj["choices"] as? [[String: Any]], let delta = choices.first?["delta"] as? [String: Any],
                           let t = delta["content"] as? String, !t.isEmpty {
                            continuation.yield(t)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One agent step: the whole reply at once, with any tool calls.
    public func complete(system: String, messages: [ChatMessage], tools: [ToolSchema], temperature: Double = 0.3,
                         maxTokens: Int = 1200) async throws -> ChatMessage {
        let bytes = try await send { nr in
            try Self.body(provider: provider, system: system, messages: messages, tools: tools, temperature: temperature,
                          noReasoning: nr, stream: false, maxTokens: maxTokens)
        }
        var raw = Data()
        for try await b in bytes { raw.append(b) }
        return try Self.parseCompletion(raw, provider: provider.name)
    }

    static func parseCompletion(_ data: Data, provider: String) throws -> ChatMessage {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CloudError.http(0, "\(provider) sent an unreadable reply.") }
        if let err = obj["error"] as? [String: Any] { throw error(status: 0, body: "\(err["message"] ?? err)", provider: provider) }
        guard let choice = (obj["choices"] as? [[String: Any]])?.first, let msg = choice["message"] as? [String: Any] else {
            throw CloudError.http(0, "\(provider) sent an empty reply.")
        }
        var calls: [ToolCall] = []
        for c in msg["tool_calls"] as? [[String: Any]] ?? [] {
            guard let f = c["function"] as? [String: Any], let name = f["name"] as? String else { continue }
            var args: [String: JSONValue] = [:]
            if let s = f["arguments"] as? String, let d = s.data(using: .utf8), case .object(let o)? = try? JSONDecoder().decode(JSONValue.self, from: d) {
                args = o
            }
            calls.append(ToolCall(name: name, arguments: args))
        }
        let text = Agent.stripThinking((msg["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return ChatMessage(role: "assistant", content: text, toolCalls: calls.isEmpty ? nil : calls)
    }

    static func error(status: Int, body: String, provider: String) -> CloudError {
        let lower = body.lowercased()
        // 413 "request too large … tokens per minute" is the per-minute budget too.
        if status == 429 || status == 413 || lower.contains("rate limit") || lower.contains("rate_limit") { return .rateLimited(provider) }
        if status == 401 || status == 403 || lower.contains("invalid api key") { return .badKey(provider) }
        if status == 402 { return .rateLimited(provider) }   // OpenRouter: free allowance used up (never pay)
        if let data = body.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
            return .http(status, msg)
        }
        return .http(status, String(body.prefix(300)))
    }
}

/// What each provider says is left this minute and today (from its rate-limit headers), and when a provider
/// refused us, so the next turn skips it until it's ready again.
public actor RateBudget {
    public static let shared = RateBudget()
    struct State {
        var remainingTokens: Int?
        var tokensResetAt = Date.distantPast
        var remainingRequests: Int?
        var requestsResetAt = Date.distantPast
        var blockedUntil = Date.distantPast
    }
    private var states: [String: State] = [:]

    /// True when a request of about `tokens` should fit right now.
    public func canAfford(_ provider: String, tokens: Int) -> Bool {
        guard let s = states[provider] else { return true }
        let now = Date()
        if now < s.blockedUntil { return false }
        if let r = s.remainingRequests, r <= 0, now < s.requestsResetAt { return false }
        if let t = s.remainingTokens, now < s.tokensResetAt, t < tokens { return false }
        return true
    }

    /// "4100 tokens left, resets in 12s" for the turn log.
    public func summary(_ provider: String) -> String {
        guard let s = states[provider] else { return "no limits seen yet" }
        if s.blockedUntil > Date() { return "paused for \(Int(s.blockedUntil.timeIntervalSinceNow))s after a refusal" }
        let t = s.remainingTokens.map(String.init) ?? "?"
        return "\(t) tokens left, resets in \(max(0, Int(s.tokensResetAt.timeIntervalSinceNow.rounded())))s"
    }

    func update(_ provider: String, from resp: HTTPURLResponse) {
        var s = states[provider] ?? State()
        let now = Date()
        func header(_ names: String...) -> String? { names.lazy.compactMap { resp.value(forHTTPHeaderField: $0) }.first }
        if let t = header("x-ratelimit-remaining-tokens", "x-ratelimit-remaining-tokens-minute").flatMap(Int.init) { s.remainingTokens = t }
        if let r = header("x-ratelimit-reset-tokens").flatMap(Self.seconds) { s.tokensResetAt = now.addingTimeInterval(r) }
        else if s.remainingTokens != nil, header("x-ratelimit-remaining-tokens-minute") != nil { s.tokensResetAt = now.addingTimeInterval(60) }
        if let n = header("x-ratelimit-remaining-requests", "x-ratelimit-remaining").flatMap(Int.init) { s.remainingRequests = n }
        if let r = header("x-ratelimit-reset-requests").flatMap(Self.seconds) { s.requestsResetAt = now.addingTimeInterval(r) }
        else if let ms = header("x-ratelimit-reset").flatMap(Double.init), ms > 1e12 { s.requestsResetAt = Date(timeIntervalSince1970: ms / 1000) }
        if [429, 413, 402].contains(resp.statusCode) {
            let wait = header("retry-after").flatMap(Double.init) ?? max(s.requestsResetAt.timeIntervalSince(now), 30)
            s.blockedUntil = now.addingTimeInterval(min(wait, 6 * 3600))
        }
        states[provider] = s
    }

    /// Parses durations like "7.66s", "2m59.56s", "1h2m3s", "450ms".
    static func seconds(_ s: String) -> Double? {
        var total = 0.0, number = ""
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isNumber || c == "." { number.append(c); i += 1; continue }
            guard let v = Double(number) else { return nil }
            if c == "m", i + 1 < chars.count, chars[i + 1] == "s" { total += v / 1000; i += 2 }
            else if c == "h" { total += v * 3600; i += 1 }
            else if c == "m" { total += v * 60; i += 1 }
            else if c == "s" { total += v; i += 1 }
            else { return nil }
            number = ""
        }
        if !number.isEmpty { total += Double(number) ?? 0 }
        return total
    }
}

/// Agent steps on a fast provider, falling through to the next one (and finally Gemini or the local model)
/// when one is over its limit, slow or failing. A task that had to leave a provider doesn't come back to it.
@MainActor
public final class RoutedAgentModel: AgentModel {
    public let fast: [OpenAIChatClient]
    public let fallback: AgentModel
    public private(set) var lastRoute = ""
    private var skipped = Set<String>()
    private var current: String?

    public init(fast: [OpenAIChatClient], fallback: AgentModel) {
        self.fast = fast
        self.fallback = fallback
    }

    public var displayName: String {
        current.flatMap { id in fast.first { $0.provider.id == id }?.provider.name } ?? fallback.displayName
    }

    public func step(system: String, history: [ChatMessage], tools: [ToolSchema], config: AgentConfig,
                     onText: @escaping (String) -> Void) async throws -> ChatMessage {
        for client in fast where !skipped.contains(client.provider.id) {
            let need = client.estimateTokens(system: system, messages: history, tools: tools, output: 1200)
            guard await RateBudget.shared.canAfford(client.provider.id, tokens: need) else {
                lastRoute = "\(client.provider.name) over its limit"
                continue
            }
            do {
                let reply = try await client.complete(system: system, messages: history, tools: tools)
                // An empty reply (no words, no tool calls) happens when a provider truncates or hides its answer:
                // treat it like a failure and let the next provider write the step.
                if reply.content.isEmpty, reply.toolCalls?.isEmpty ?? true {
                    skipped.insert(client.provider.id)
                    lastRoute = "\(client.provider.name): empty reply"
                    continue
                }
                current = client.provider.id
                lastRoute = client.provider.name
                if !reply.content.isEmpty { onText(reply.content) }
                return reply
            } catch let e as CloudError where !GeminiTalkBrain.isOffline(e) {
                skipped.insert(client.provider.id)
                lastRoute = "\(client.provider.name): \(e.errorDescription ?? "failed")"
            }
        }
        current = nil
        return try await fallback.step(system: system, history: history, tools: tools, config: config, onText: onText)
    }
}
