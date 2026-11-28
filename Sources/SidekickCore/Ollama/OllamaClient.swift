import Foundation

public enum OllamaError: LocalizedError, Equatable {
    case notLocal(String)
    case cloudModel(String)
    case notRunning
    case http(Int, String)
    case server(String)

    public var errorDescription: String? {
        switch self {
        case .notLocal(let url):
            return "Refusing to use \(url): Sidekick only talks to an Ollama server on this Mac (localhost)."
        case .cloudModel(let name):
            return "\(name) is an Ollama cloud model. Sidekick only uses models that run on this Mac."
        case .notRunning:
            return "Can't reach Ollama. Open the Ollama app (or run `ollama serve`) and try again."
        case .http(let code, let body):
            if body.contains("not found") {
                return "Ollama says the model isn't installed (\(body)). Pick an installed model in Settings or run `ollama pull <model>`."
            }
            return "Ollama returned HTTP \(code): \(body)"
        case .server(let msg):
            return "Ollama error: \(msg)"
        }
    }
}

/// Minimal client for the local Ollama HTTP API. It never contacts anything but localhost.
public struct OllamaClient: Sendable {
    public let baseURL: URL

    public init(baseURL: URL = URL(string: "http://127.0.0.1:11434")!) throws {
        guard Self.isLocal(baseURL) else { throw OllamaError.notLocal(baseURL.absoluteString) }
        self.baseURL = baseURL
    }

    /// One context size for every request. Ollama reloads the model when `num_ctx` changes,
    /// which costs seconds and drops the prompt cache, so the agent, the companion and warm-up all share it.
    public static let contextLength = 8192

    public static func isLocal(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    /// Ollama "cloud" models (e.g. `gemma4:cloud`, `gemma4:31b-cloud`) run remotely; never use them.
    public static func isCloudModel(_ name: String) -> Bool {
        let tag = name.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        return tag == "cloud" || tag.hasSuffix("-cloud") || name.hasSuffix("-cloud")
    }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 300   // first load of a model can take a while
        cfg.timeoutIntervalForResource = 900
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    public func version() async throws -> String {
        struct V: Decodable { let version: String }
        let data = try await get("api/version")
        return try JSONDecoder().decode(V.self, from: data).version
    }

    public func localModels() async throws -> [LocalModel] {
        struct Tags: Decodable { let models: [LocalModel] }
        let data = try await get("api/tags")
        return try JSONDecoder().decode(Tags.self, from: data).models
            .filter { !Self.isCloudModel($0.name) }
            .sorted { $0.name < $1.name }
    }

    public struct ModelInfo: Sendable, Equatable {
        public var capabilities: [String]
        /// Allowed values of the `think` flag. `[true]` means the model always reasons and can't be switched off.
        public var thinkingValues: [Bool]
        public var supportsTools: Bool { capabilities.contains("tools") }
        public var supportsThinking: Bool { capabilities.contains("thinking") }
    }

    public func modelInfo(_ name: String) async throws -> ModelInfo {
        struct Show: Decodable {
            struct Thinking: Decodable { let values: [Bool]? }
            let capabilities: [String]?
            let thinking: Thinking?
        }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/show"))
        req.httpMethod = "POST"
        req.httpBody = try JSONEncoder().encode(["model": name])
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: req) } catch let e as URLError where e.code == .cannotConnectToHost {
            throw OllamaError.notRunning
        }
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw OllamaError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        let show = try JSONDecoder().decode(Show.self, from: data)
        let caps = show.capabilities ?? ["completion"]
        return ModelInfo(capabilities: caps, thinkingValues: show.thinking?.values ?? (caps.contains("thinking") ? [false, true] : [false]))
    }

    /// Unloads the model from RAM right away (used when the user wants memory back).
    public func unload(model: String) async {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/generate"))
        req.httpMethod = "POST"
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "keep_alive": 0])
        _ = try? await Self.session.data(for: req)
    }

    private func get(_ path: String) async throws -> Data {
        do {
            let (data, resp) = try await Self.session.data(from: baseURL.appendingPathComponent(path))
            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                throw OllamaError.http(http.statusCode, String(decoding: data, as: UTF8.self))
            }
            return data
        } catch let e as URLError where e.code == .cannotConnectToHost || e.code == .networkConnectionLost || e.code == .timedOut {
            throw OllamaError.notRunning
        }
    }

    struct ChatParams: Sendable {
        var model: String
        var messages: [ChatMessage]
        var tools: [ToolSchema]
        var think: Bool?
        var keepAlive: String
        var numCtx: Int
        var temperature: Double
    }

    /// Streams /api/chat. Cancelling the consuming task cancels the HTTP request.
    func streamChat(_ p: ChatParams) -> AsyncThrowingStream<ChatChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !Self.isCloudModel(p.model) else { throw OllamaError.cloudModel(p.model) }
                    // Thinking text is never sent back to the model; it only costs context.
                    let msgs = p.messages.map { m -> ChatMessage in var m = m; m.thinking = nil; return m }
                    let body = ChatRequest(
                        model: p.model, messages: msgs, tools: p.tools.isEmpty ? nil : p.tools,
                        stream: true, think: p.think, keepAlive: p.keepAlive,
                        options: .init(numCtx: p.numCtx, temperature: p.temperature))
                    var req = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.httpBody = try JSONEncoder().encode(body)

                    let (bytes, resp): (URLSession.AsyncBytes, URLResponse)
                    do {
                        (bytes, resp) = try await Self.session.bytes(for: req)
                    } catch let e as URLError where e.code == .cannotConnectToHost || e.code == .networkConnectionLost {
                        throw OllamaError.notRunning
                    }
                    if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                        var text = ""
                        for try await line in bytes.lines { text += line }
                        if let data = text.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let err = obj["error"] as? String { text = err }
                        throw OllamaError.http(http.statusCode, text)
                    }
                    let decoder = JSONDecoder()
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard !line.isEmpty, let data = line.data(using: .utf8) else { continue }
                        let chunk = try decoder.decode(ChatChunk.self, from: data)
                        if let err = chunk.error { throw OllamaError.server(err) }
                        continuation.yield(chunk)
                        if chunk.done { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
