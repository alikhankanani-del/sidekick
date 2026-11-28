import Foundation

/// Talk brain on the Claude Code CLI (`claude -p`), the way Atticus does it: the process is started ahead
/// (`prewarm`, called when the talk key goes down) and waits on stdin, so its ~5 s startup happens while the user
/// is still talking. Each process answers one turn; the conversation so far goes in the message as text.
/// Runs on whatever the CLI is signed in with (a Claude plan's usage limits, no API key).
public final class ClaudeTalkBrain: TalkBrain {
    public var model = "haiku"
    /// This turn is a problem to work out (a test question, maths): it's answered by a stronger model that takes time
    /// to think, in a process of its own. Set per turn by the caller; reset after each answer.
    public var reasoning = false
    public var reasoningModel = "sonnet"
    public var backgroundStatus: String?
    public var turnHint: String?
    /// Each finished answer's cost at API list prices and Claude's latest plan-limit status (for the usage meter).
    public var onUsage: ((_ costUSD: Double, _ rateLimit: [String: Any]?) -> Void)?
    public private(set) var history: [ChatMessage] = []
    public init() {}
    public var coordinateMode: CoordinateMode { .normalizedYX }
    public var displayName: String { "Claude" }

    private struct Warm {
        let process: Process
        let input: FileHandle
        let output: FileHandle
        /// What the CLI printed to stderr, kept in a file so a chatty CLI can never block on a full pipe.
        let errorLog: URL
        let started: Date
    }
    private var warm: Warm?
    private let lock = NSLock()
    /// A process waiting longer than this is replaced: a CLI left idle for long can die or go stale
    /// (signed out, updated in place), and then answers nothing.
    private static let maxWarmAge: TimeInterval = 120

    public static var executable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public func reset() { history.removeAll() }

    /// Starts the next turn's process now if none is waiting.
    public func prewarm() {
        lock.lock(); defer { lock.unlock() }
        if let w = warm, w.process.isRunning, Date().timeIntervalSince(w.started) < Self.maxWarmAge { return }
        if let w = warm, w.process.isRunning { w.process.terminate() }
        warm = try? spawn()
    }

    /// Stops a waiting process (quit, or the brain was switched off).
    public func shutdown() {
        lock.lock(); defer { lock.unlock() }
        if let w = warm, w.process.isRunning { w.process.terminate() }
        warm = nil
    }

    private func spawn(model: String? = nil, effort: String = "low") throws -> Warm {
        let model = model ?? self.model
        guard let exe = Self.executable else { throw CloudError.missingKey("Claude Code") }
        let p = Process()
        p.executableURL = exe
        // No tools, no MCP, no settings files, no saved session: Claude can only write text back.
        p.currentDirectoryURL = FileManager.default.temporaryDirectory
        p.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                       "--include-partial-messages", "--model", model, "--effort", effort, "--tools", "",
                       "--system-prompt", TalkPrompt.full(memory: MemoryStore().promptText),
                       "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence", "--disable-slash-commands"]
        var env = ProcessInfo.processInfo.environment
        env["CLAUDE_CODE_MESSAGES_PROMPT_CACHE_TTL"] = "5m"
        p.environment = env
        let input = Pipe(), output = Pipe()
        let errorLog = FileManager.default.temporaryDirectory.appendingPathComponent("sidekick-claude-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: errorLog.path, contents: nil)
        p.standardInput = input
        p.standardOutput = output
        p.standardError = (try? FileHandle(forWritingTo: errorLog)) ?? FileHandle.nullDevice
        try p.run()
        return Warm(process: p, input: input.fileHandleForWriting, output: output.fileHandleForReading,
                    errorLog: errorLog, started: Date())
    }

    /// The waiting process when it's still usable, otherwise a new one. `fresh` says which.
    private func take() throws -> (warm: Warm, fresh: Bool) {
        lock.lock(); defer { lock.unlock() }
        let w = warm
        warm = nil
        if let w, w.process.isRunning, Date().timeIntervalSince(w.started) < Self.maxWarmAge { return (w, false) }
        if let w, w.process.isRunning { w.process.terminate() }
        if let w { try? FileManager.default.removeItem(at: w.errorLog) }
        return (try spawn(), true)
    }

    /// The last lines Claude Code printed to stderr, for an error message.
    private static func errorTail(_ w: Warm) -> String {
        let text = (try? String(contentsOf: w.errorLog, encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.suffix(3).joined(separator: " ").prefix(240).description
    }

    public func respond(to transcript: String, context: ScreenContext?, screenshots: [Data], extra: String?,
                        onText: @escaping (String) -> Void) async throws -> String {
        if reasoning {
            reasoning = false
            // Not the waiting Haiku process: a fresh one with the stronger model and high effort (it thinks first).
            return try await run(try spawn(model: reasoningModel, effort: "high"), transcript: transcript, context: context,
                                 screenshots: screenshots, extra: extra, onText: onText)
        }
        let first = try take()
        var gotText = false
        let track: (String) -> Void = { raw in gotText = true; onText(raw) }
        do {
            return try await run(first.warm, transcript: transcript, context: context, screenshots: screenshots, extra: extra, onText: track)
        } catch let e as ClaudeCodeError where !first.fresh && !gotText {
            // The process started ahead of time failed before saying anything (it had died or gone stale):
            // try once more with a brand new one before giving up.
            _ = e
            let retry = try spawn()
            return try await run(retry, transcript: transcript, context: context, screenshots: screenshots, extra: extra, onText: onText)
        }
    }

    private func run(_ w: Warm, transcript: String, context: ScreenContext?, screenshots: [Data], extra: String?,
                     onText: @escaping (String) -> Void) async throws -> String {
        defer {
            if w.process.isRunning { w.process.terminate() }
            try? FileManager.default.removeItem(at: w.errorLog)
        }
        let past = history.suffix(8).map { "\($0.role == "user" ? "They said" : "You said"): \($0.content)" }.joined(separator: "\n")
        let text = (past.isEmpty ? "" : "<conversation>\n\(past)\n</conversation>\n")
            + "<screen>\n\(context?.promptText ?? "Screen: not available.")\n</screen>\n"
            + (extra.map { "<web_results>\n\($0)\n</web_results>\n" } ?? "")
            + "<agents>\n\(backgroundStatus ?? "No background agents are running or have run.")\n</agents>\n"
            + (turnHint.map { "<how_to_answer>\($0)</how_to_answer>\n" } ?? "")
            + "They said: \(transcript)"
        let images: [[String: Any]] = screenshots.map {
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64EncodedString()]]
        }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": images + [["type": "text", "text": text]]]]
        var line = try JSONSerialization.data(withJSONObject: message)
        line.append(0x0A)
        do {
            // Fails when the waiting process has already quit.
            try w.input.write(contentsOf: line)
            try w.input.close()
        } catch {
            throw ClaudeCodeError.noAnswer(Self.errorTail(w))
        }

        var raw = ""
        var rateLimit: [String: Any]?
        for try await row in w.output.bytes.lines {
            try Task.checkCancellation()
            guard let obj = try? JSONSerialization.jsonObject(with: Data(row.utf8)) as? [String: Any] else { continue }
            if obj["type"] as? String == "stream_event", let event = obj["event"] as? [String: Any],
               event["type"] as? String == "content_block_delta", let delta = event["delta"] as? [String: Any],
               let t = delta["text"] as? String {
                raw += t
                onText(raw)
            } else if obj["type"] as? String == "rate_limit_event" {
                rateLimit = obj["rate_limit_info"] as? [String: Any]
            } else if obj["type"] as? String == "result" {
                onUsage?(obj["total_cost_usd"] as? Double ?? 0, rateLimit)
                if obj["is_error"] as? Bool == true {
                    let msg = obj["result"] as? String ?? ""
                    let lower = msg.lowercased()
                    if lower.contains("not logged in") || msg.contains("/login") || lower.contains("invalid api key") {
                        throw CloudError.badKey("Claude Code (run claude in Terminal and type /login)")
                    }
                    // Only a real limit or overload counts as "busy"; anything else is shown as it is.
                    if rateLimit?["status"] as? String == "rejected" || lower.contains("usage limit")
                        || lower.contains("rate limit") || lower.contains("overloaded") || lower.contains("529") {
                        throw CloudError.rateLimited("Claude")
                    }
                    throw ClaudeCodeError.failed(msg.isEmpty ? Self.errorTail(w) : String(msg.prefix(200)))
                }
                if raw.isEmpty, let r = obj["result"] as? String { raw = r; onText(raw) }
                break
            }
        }
        if raw.isEmpty { throw ClaudeCodeError.noAnswer(Self.errorTail(w)) }

        let reply = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        history.append(.user(transcript))
        history.append(ChatMessage(role: "assistant", content: Directives.parse(reply, context: context, mode: .normalizedYX).spoken))
        if history.count > 16 { history.removeFirst(history.count - 16) }
        prewarm()   // a follow-up usually comes within seconds
        return reply
    }
}

/// Claude Code failing for a reason other than being busy, with what it said, so the companion can show the real
/// problem instead of "Claude's swamped".
public enum ClaudeCodeError: LocalizedError {
    /// The CLI stopped without answering; the text is the end of what it printed, if anything.
    case noAnswer(String)
    /// The CLI answered with an error.
    case failed(String)

    /// The CLI's sign-in is missing or expired ("Not logged in", "Failed to authenticate", "run claude auth login").
    public static func isSignedOut(_ msg: String) -> Bool {
        let m = msg.lowercased()
        return m.contains("not logged in") || m.contains("failed to authenticate") || m.contains("auth login") || m.contains("/login")
    }

    public var errorDescription: String? {
        switch self {
        case .noAnswer(let detail):
            return "Claude Code stopped without answering" + (detail.isEmpty ? ". Open Terminal, run claude, and check it works." : ": \(detail)")
        case .failed(let msg):
            if Self.isSignedOut(msg) {
                return "Claude Code isn't signed in anymore. Open Terminal, run claude auth login and sign in with your Claude account, then ask again."
            }
            return "Claude Code: \(msg)"
        }
    }
}
