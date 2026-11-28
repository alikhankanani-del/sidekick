import Foundation

public enum CloudError: LocalizedError, Equatable {
    case missingKey(String)
    case rateLimited(String)
    case badKey(String)
    case http(Int, String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .missingKey(let service): return "No \(service) API key yet. Add one in Sidekick Settings › AI."
        case .rateLimited(let service): return "\(service)'s free limit is used up for now."
        case .badKey(let service): return "\(service) rejected the API key. Check it in Sidekick Settings › AI."
        case .http(let code, let msg): return "Cloud request failed (HTTP \(code)): \(msg)"
        case .network(let msg): return "Can't reach the internet: \(msg)"
        }
    }

    /// Errors where falling back to the local model makes sense.
    public var shouldFallBack: Bool {
        switch self {
        case .rateLimited, .network, .missingKey: return true
        case .http(let code, _): return code >= 500
        case .badKey: return true
        }
    }
}

/// Google Gemini via the `streamGenerateContent` REST endpoint (Server-Sent Events).
/// Only the API key in the header is sent; nothing else identifies the user.
public struct GeminiClient: Sendable {
    public let apiKey: String
    public var model: String

    public static let defaultModel = "gemini-3.8-flash"
    /// Lighter model tried when the chosen one is overloaded.
    public static let overflowModel = "gemini-3.5-flash-lite"
    /// Models that rejected `thinkingLevel: minimal` (remembered for this run of the app).
    nonisolated(unsafe) static var minimalRefused = Set<String>()

    public init(apiKey: String, model: String = GeminiClient.defaultModel) {
        self.apiKey = apiKey
        self.model = model
    }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 180
        return URLSession(configuration: cfg)
    }()

    /// One streamed response: text deltas as they arrive, then the complete reply parts.
    public enum Event: Sendable {
        case text(String)
        case done(parts: [JSONValue])
    }

    public func stream(system: String?, contents: [JSONValue], tools: [JSONValue] = [], temperature: Double = 0.6,
                       thinkingLevel: String? = "low") -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !apiKey.isEmpty else { throw CloudError.missingKey("Gemini") }
                    var body: [String: JSONValue] = ["contents": .array(contents)]
                    if let system { body["systemInstruction"] = ["parts": [["text": .string(system)]]] }
                    if !tools.isEmpty { body["tools"] = [["functionDeclarations": .array(tools)]] }
                    // "minimal" thinking is fastest, but not every model accepts it; fall back to "low" once if refused.
                    var level = thinkingLevel
                    if level == "minimal", Self.minimalRefused.contains(model) { level = "low" }
                    func payload(_ level: String?) throws -> Data {
                        var gen: [String: JSONValue] = ["temperature": .number(temperature)]
                        if let level { gen["thinkingConfig"] = ["thinkingLevel": .string(level)] }
                        var b = body
                        b["generationConfig"] = .object(gen)
                        return try JSONEncoder().encode(JSONValue.object(b))
                    }
                    // "High demand" (503) and other server hiccups are common on the free tier: retry briefly,
                    // then try the lighter Flash-Lite model, before giving up (callers then fall back to local).
                    var attempts: [(model: String, delay: UInt64)] = [(model, 0), (model, 700_000_000), (Self.overflowModel, 0)]
                        .filter { $0.model != Self.overflowModel || model != Self.overflowModel }
                    var opened: URLSession.AsyncBytes?
                    var lastError: Error = CloudError.http(503, "Gemini is busy.")
                    var index = 0
                    while index < attempts.count {
                        let attempt = attempts[index]
                        index += 1
                        if attempt.delay > 0 { try await Task.sleep(nanoseconds: attempt.delay) }
                        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(attempt.model):streamGenerateContent?alt=sse")!
                        var req = URLRequest(url: url)
                        req.httpMethod = "POST"
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
                        req.httpBody = try payload(level)
                        let (bytes, resp): (URLSession.AsyncBytes, URLResponse)
                        do { (bytes, resp) = try await Self.session.bytes(for: req) } catch let e as URLError {
                            if e.code == .cancelled { throw CancellationError() }
                            throw CloudError.network(e.localizedDescription)
                        }
                        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                        if status == 200 { opened = bytes; break }
                        var text = ""
                        for try await line in bytes.lines { text += line }
                        lastError = Self.error(status: status, body: text)
                        if status == 400, level == "minimal", text.lowercased().contains("think") {
                            Self.minimalRefused.insert(attempt.model)
                            level = "low"
                            attempts.insert((attempt.model, 0), at: index)
                            continue
                        }
                        // Free-tier rate limit: Flash-Lite has its own quota, so try it before giving up.
                        if status == 429, attempt.model != Self.overflowModel {
                            attempts = [(Self.overflowModel, 0)]
                            index = 0
                            continue
                        }
                        // Only overload/server errors are worth retrying; a bad key or bad request isn't.
                        guard status >= 500 else { throw lastError }
                    }
                    guard let bytes = opened else { throw lastError }
                    var parts: [JSONValue] = []
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let data = json.data(using: .utf8),
                              let event = try? JSONDecoder().decode(JSONValue.self, from: data) else { continue }
                        if case .object(let o) = event, let err = o["error"] { throw Self.error(status: 0, body: err.description) }
                        for part in Self.parts(of: event) {
                            parts.append(part)
                            if case .object(let p) = part, p["thought"]?.boolValue != true, let t = p["text"]?.stringValue, !t.isEmpty {
                                continuation.yield(.text(t))
                            }
                        }
                    }
                    continuation.yield(.done(parts: parts))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Like `stream`, but if the chosen model hasn't started answering within `seconds` (the free tier sometimes
    /// queues requests for 20–50 s), the same request also goes to Flash-Lite, and whichever starts first wins.
    /// The loser is cancelled. `onWinner` gets the model that answered. Costs nothing extra on the free tier
    /// beyond one more request on slow turns (Flash-Lite has its own quota).
    /// If neither has started after `giveUpAfter` seconds, it fails as "busy" rather than hanging for a minute.
    public func hedgedStream(after seconds: Double, giveUpAfter deadline: Double = 20, system: String?, contents: [JSONValue], temperature: Double = 0.6,
                             thinkingLevel: String? = "low", onWinner: @escaping @Sendable (String) -> Void = { _ in }) -> AsyncThrowingStream<Event, Error> {
        guard model != Self.overflowModel else {
            onWinner(model)
            return stream(system: system, contents: contents, temperature: temperature, thinkingLevel: thinkingLevel)
        }
        let primary = self
        var backup = self
        backup.model = Self.overflowModel
        return AsyncThrowingStream { continuation in
            let race = HedgeRace()
            func run(_ client: GeminiClient, index: Int, delay: Double) -> Task<Void, Never> {
                Task {
                    if delay > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                        guard !Task.isCancelled, await race.shouldStartBackup() else { return }
                    }
                    do {
                        for try await event in client.stream(system: system, contents: contents, temperature: temperature, thinkingLevel: thinkingLevel) {
                            guard await race.claim(index) else { return }
                            if await race.announce(index) { onWinner(client.model) }
                            continuation.yield(event)
                        }
                        if await race.winner == index { continuation.finish() }
                    } catch {
                        if Task.isCancelled { return }
                        if await race.failed(index, error: error) { continuation.finish(throwing: error) }
                    }
                }
            }
            let a = run(primary, index: 0, delay: 0)
            let b = run(backup, index: 1, delay: seconds)
            Task {
                // Once one side wins, stop the other so it doesn't use quota or bandwidth.
                let w = await race.waitForWinner()
                if w == 0 { b.cancel() } else if w == 1 { a.cancel() }
            }
            let watchdog = Task {
                try? await Task.sleep(nanoseconds: UInt64(deadline * 1e9))
                guard !Task.isCancelled, await race.giveUp() else { return }
                a.cancel(); b.cancel()
                continuation.finish(throwing: CloudError.http(503, "Gemini is overloaded right now (Google's side). It usually clears within minutes."))
            }
            continuation.onTermination = { _ in a.cancel(); b.cancel(); watchdog.cancel() }
        }
    }

    static func parts(of event: JSONValue) -> [JSONValue] {
        guard case .object(let o) = event, let candidates = o["candidates"]?.arrayValue,
              case .object(let first)? = candidates.first, case .object(let content)? = first["content"],
              let parts = content["parts"]?.arrayValue else { return [] }
        return parts
    }

    static func error(status: Int, body: String) -> CloudError {
        let lower = body.lowercased()
        if status == 429 || lower.contains("resource_exhausted") || lower.contains("quota") { return .rateLimited("Gemini") }
        if status == 503 || lower.contains("high demand") || lower.contains("overloaded") || lower.contains("unavailable") {
            return .http(503, "Gemini is overloaded right now (Google's side). It usually clears within minutes.")
        }
        if status == 401 || status == 403 || lower.contains("api key not valid") || lower.contains("permission_denied") { return .badKey("Gemini") }
        // Pull the human-readable message out of Google's error JSON when present.
        if let data = body.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let err = (obj["error"] as? [String: Any]) ?? obj
            if let msg = err["message"] as? String { return .http(status, msg) }
        }
        return .http(status, String(body.prefix(300)))
    }

    // MARK: Message mapping

    /// Converts the shared chat history into Gemini `contents`. Tool results that answer one model turn are
    /// grouped into a single user turn, which Gemini requires when the model made several calls at once.
    public static func contents(from history: [ChatMessage]) -> [JSONValue] {
        var out: [JSONValue] = []
        var pendingResponses: [JSONValue] = []
        func flush() {
            if !pendingResponses.isEmpty { out.append(["role": "user", "parts": .array(pendingResponses)]) }
            pendingResponses = []
        }
        for m in history {
            switch m.role {
            case "tool":
                pendingResponses.append(["functionResponse": ["name": .string(m.toolName ?? "tool"),
                                                              "response": ["result": .string(m.content)]]])
            case "assistant":
                flush()
                if let raw = m.providerParts, case .array(let parts) = raw, !parts.isEmpty {
                    out.append(["role": "model", "parts": .array(parts)])
                } else {
                    var parts: [JSONValue] = []
                    if !m.content.isEmpty { parts.append(["text": .string(m.content)]) }
                    for c in m.toolCalls ?? [] {
                        // Calls made by another model (a task that started on Groq) have no Gemini thought signature;
                        // Gemini's documented placeholder lets it accept them.
                        parts.append(["functionCall": ["name": .string(c.function.name), "args": .object(c.function.arguments)],
                                      "thoughtSignature": "skip_thought_signature_validator"])
                    }
                    if !parts.isEmpty { out.append(["role": "model", "parts": .array(parts)]) }
                }
            case "system":
                continue
            default:
                flush()
                var parts: [JSONValue] = m.images.map { ["inlineData": ["mimeType": "image/jpeg", "data": .string($0.base64EncodedString())]] }
                parts.append(["text": .string(m.content.isEmpty ? " " : m.content)])
                out.append(["role": "user", "parts": .array(parts)])
            }
        }
        flush()
        return out
    }

    /// Ollama-style tool schemas → Gemini function declarations.
    public static func declarations(from tools: [ToolSchema]) -> [JSONValue] {
        tools.map { t in
            var params = t.function.parameters
            // Gemini rejects an object schema with no properties; omit parameters entirely instead.
            if case .object(let o) = params, case .object(let props)? = o["properties"], props.isEmpty { params = .null }
            var d: [String: JSONValue] = ["name": .string(t.function.name), "description": .string(t.function.description)]
            if params != .null { d["parameters"] = params }
            return .object(d)
        }
    }
}

/// Gemini as the brain for `Agent` (function calling with the same tools, approvals and limits).
@MainActor
public final class GeminiAgentModel: AgentModel {
    public var client: GeminiClient
    public init(client: GeminiClient) { self.client = client }
    public var displayName: String { "Gemini" }

    public func step(system: String, history: [ChatMessage], tools: [ToolSchema], config: AgentConfig,
                     onText: @escaping (String) -> Void) async throws -> ChatMessage {
        var text = ""
        var parts: [JSONValue] = []
        for try await event in client.stream(system: system, contents: GeminiClient.contents(from: history),
                                             tools: GeminiClient.declarations(from: tools), temperature: 0.4, thinkingLevel: "low") {
            switch event {
            case .text(let t): text += t; onText(t)
            case .done(let p): parts = p
            }
        }
        var calls: [ToolCall] = []
        for part in parts {
            if case .object(let p) = part, case .object(let fc)? = p["functionCall"], let name = fc["name"]?.stringValue {
                var args: [String: JSONValue] = [:]
                if case .object(let a)? = fc["args"] { args = a }
                calls.append(ToolCall(name: name, arguments: args))
            }
        }
        var reply = ChatMessage(role: "assistant", content: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                toolCalls: calls.isEmpty ? nil : calls)
        reply.providerParts = .array(parts)
        return reply
    }
}

/// Tries the cloud model first and switches to the local one when the cloud is unavailable
/// (no key, offline, free limit reached). `onFallback` tells the UI why.
@MainActor
public final class FallbackAgentModel: AgentModel {
    public let primary: AgentModel
    public let backup: AgentModel
    public var onFallback: ((String) -> Void)?
    private var usingBackup = false

    public init(primary: AgentModel, backup: AgentModel) {
        self.primary = primary
        self.backup = backup
    }

    public var displayName: String { usingBackup ? backup.displayName : primary.displayName }

    public func step(system: String, history: [ChatMessage], tools: [ToolSchema], config: AgentConfig,
                     onText: @escaping (String) -> Void) async throws -> ChatMessage {
        if !usingBackup {
            do {
                return try await primary.step(system: system, history: history, tools: tools, config: config, onText: onText)
            } catch let e as CloudError where e.shouldFallBack {
                usingBackup = true
                onFallback?(e.errorDescription ?? "Cloud unavailable")
            }
        }
        // The local model can't read Gemini's raw parts or images; give it plain text history.
        let plain = history.map { m -> ChatMessage in var m = m; m.providerParts = nil; m.images = []; return m }
        return try await backup.step(system: system, history: plain, tools: tools, config: config, onText: onText)
    }
}

/// Bookkeeping for `hedgedStream`: who answered first, and whether both sides failed.
actor HedgeRace {
    private(set) var winner: Int?
    private var announced = false
    private var failures: [Int: Error] = [:]
    private var backupStarted = false
    private var waiters: [CheckedContinuation<Int?, Never>] = []

    func claim(_ index: Int) -> Bool {
        if winner == nil {
            winner = index
            waiters.forEach { $0.resume(returning: index) }
            waiters.removeAll()
        }
        return winner == index
    }

    func announce(_ index: Int) -> Bool {
        guard winner == index, !announced else { return false }
        announced = true
        return true
    }

    /// The backup only starts if nobody has answered and the primary hasn't already failed outright.
    func shouldStartBackup() -> Bool {
        guard winner == nil, failures[0] == nil else { return false }
        backupStarted = true
        return true
    }

    /// Returns true when this failure should end the stream (no winner and nothing else still trying).
    func failed(_ index: Int, error: Error) -> Bool {
        guard winner == nil || winner == index else { return false }
        failures[index] = error
        if winner == index { return true }
        let othersRunning = index == 0 ? backupStarted && failures[1] == nil : failures[0] == nil
        if !othersRunning {
            waiters.forEach { $0.resume(returning: nil) }
            waiters.removeAll()
        }
        return !othersRunning
    }

    /// Deadline reached with nobody answering: claim the race for "nobody" so late answers are ignored.
    func giveUp() -> Bool {
        guard winner == nil else { return false }
        winner = -1
        waiters.forEach { $0.resume(returning: nil) }
        waiters.removeAll()
        return true
    }

    func waitForWinner() async -> Int? {
        if let winner { return winner }
        return await withCheckedContinuation { waiters.append($0) }
    }
}
