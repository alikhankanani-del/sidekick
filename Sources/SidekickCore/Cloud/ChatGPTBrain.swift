import Foundation

/// One question to ChatGPT through OpenAI's Codex command-line tool (`codex exec`), which signs in with a ChatGPT
/// plan (Plus, Pro…) the way Claude Code signs in with a Claude plan: no API key, nothing billed beyond the plan.
/// Every call runs in an empty folder with a read-only sandbox and no saved session, so it can only write text back.
public enum Codex {
    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    private static let lock = NSLock()
    private static var found: URL?
    private static var searched = Date.distantPast

    /// Where `codex` lives: the usual install folders first, then whatever the login shell finds on its PATH
    /// (npm installs land in different places from Mac to Mac).
    public static var executable: URL? {
        lock.lock(); defer { lock.unlock() }
        if let found, FileManager.default.isExecutableFile(atPath: found.path) { return found }
        guard Date().timeIntervalSince(searched) > 20 else { return nil }
        searched = Date()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let usual = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", "\(home)/.local/bin/codex", "\(home)/.npm-global/bin/codex",
                     "\(home)/.codex/bin/codex", "\(home)/bin/codex"]
        if let hit = usual.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            found = URL(fileURLWithPath: hit)
            return found
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lic", "command -v codex"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let kill = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: kill)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        kill.cancel()
        let path = String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        if path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) { found = URL(fileURLWithPath: path) }
        return found
    }

    /// `codex login status`: true when it is signed in (exit code 0). Takes a moment; call off the main thread.
    public static func signedIn() -> Bool {
        guard let exe = executable else { return false }
        let p = Process()
        p.executableURL = exe
        p.arguments = ["login", "status"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        p.environment = environment(for: exe)
        guard (try? p.run()) != nil else { return false }
        let kill = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: kill)
        p.waitUntilExit()
        kill.cancel()
        return p.terminationStatus == 0
    }

    /// An app started from the Finder has a bare PATH; Codex installed with npm needs `node` on it.
    private static func environment(for exe: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = [exe.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        return env
    }

    /// Asks one thing and returns the answer. `onText` gets the answer so far; Codex reports whole messages, not
    /// words as they are written, so it usually fires once.
    /// - Parameter model: empty means the default model of the signed-in plan.
    public static func run(_ prompt: String, system: String, images: [Data] = [], model: String = "", timeout: Double = 120,
                           onText: ((String) -> Void)? = nil) async throws -> String {
        guard executable != nil else {
            throw Failure(message: "Codex isn't installed on this Mac. See Sidekick Settings › AI for the two setup steps.")
        }
        do {
            return try await once(prompt, system: system, inPrompt: false, images: images, model: model, timeout: timeout, onText: onText)
        } catch let f as Failure where f.message.hasPrefix("ChatGPT didn't answer") {
            // Older Codex versions may not take the instructions as a setting: send them inside the question instead.
            try Task.checkCancellation()
            return try await once(prompt, system: system, inPrompt: true, images: images, model: model, timeout: timeout, onText: onText)
        }
    }

    private static func once(_ prompt: String, system: String, inPrompt: Bool, images: [Data], model: String, timeout: Double,
                             onText: ((String) -> Void)?) async throws -> String {
        guard let exe = executable else { throw Failure(message: "Codex isn't installed on this Mac.") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sidekick-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var args = ["exec"]
        for (i, jpeg) in images.enumerated() {
            let file = dir.appendingPathComponent("screen-\(i).jpg")
            try jpeg.write(to: file)
            args += ["--image", file.path]
        }
        args += ["--skip-git-repo-check", "--ephemeral", "--sandbox", "read-only", "--cd", dir.path, "--json", "--color", "never",
                 "-c", "model_reasoning_effort=\"low\""]
        if !inPrompt { args += ["-c", "developer_instructions=\(toml(system))"] }
        let name = model.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { args += ["--model", name] }

        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.currentDirectoryURL = dir
        p.environment = environment(for: exe)
        let input = Pipe(), output = Pipe()
        let errFile = dir.appendingPathComponent("stderr.txt")
        FileManager.default.createFile(atPath: errFile.path, contents: nil)
        p.standardInput = input
        p.standardOutput = output
        p.standardError = try? FileHandle(forWritingTo: errFile)

        return try await withTaskCancellationHandler {
            try p.run()
            let watchdog = Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
                if p.isRunning { p.terminate() }
            }
            defer { watchdog.cancel(); if p.isRunning { p.terminate() } }
            // No prompt argument: Codex reads the question from standard input.
            let question = inPrompt ? "<instructions>\n\(system)\n</instructions>\n\n\(prompt)" : prompt
            try input.fileHandleForWriting.write(contentsOf: Data(question.utf8))
            try input.fileHandleForWriting.close()

            var parts: [String] = []
            var problem = ""
            for try await row in output.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                guard let obj = try? JSONSerialization.jsonObject(with: Data(row.utf8)) as? [String: Any], let type = obj["type"] as? String else { continue }
                if type == "item.completed", let item = obj["item"] as? [String: Any] {
                    if item["type"] as? String == "agent_message", let text = item["text"] as? String, !text.isEmpty {
                        parts.append(text)
                        onText?(parts.joined(separator: "\n"))
                    } else if item["type"] as? String == "error", let m = item["message"] as? String {
                        problem = m
                    }
                } else if type == "error", let m = obj["message"] as? String {
                    problem = m
                } else if type == "turn.failed" {
                    problem = ((obj["error"] as? [String: Any])?["message"] as? String) ?? problem
                }
            }
            p.waitUntilExit()
            try Task.checkCancellation()
            let answer = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !answer.isEmpty { return answer }

            let stderr = (try? String(contentsOf: errFile, encoding: .utf8)) ?? ""
            let all = (problem + " " + stderr).lowercased()
            if all.contains("not logged in") || all.contains("401") || all.contains("unauthorized") || all.contains("codex login") {
                throw Failure(message: "ChatGPT isn't signed in. Open Terminal, run codex login and sign in with your ChatGPT account, then ask again.")
            }
            if all.contains("usage limit") || all.contains("rate limit") || all.contains("429") || all.contains("quota") {
                throw Failure(message: "Your ChatGPT plan's limit is used up for now. Try again later.")
            }
            if p.terminationReason == .uncaughtSignal { throw Failure(message: "ChatGPT took too long.") }
            let detail = (problem.isEmpty ? stderr : problem).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: "ChatGPT didn't answer. \(detail.suffix(180))")
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
    }

    /// A TOML basic string (the `-c key=value` flag parses its value as TOML).
    private static func toml(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 || u.value == 0x7F { out += String(format: "\\u%04X", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}

/// Talk brain on a ChatGPT plan, through Codex. Each turn is one `codex exec` run; the conversation so far goes in
/// the message as text, exactly like the Claude brain. The answer arrives whole, so the voice starts a little later
/// than with brains that stream.
public final class ChatGPTTalkBrain: TalkBrain {
    /// Empty: the signed-in plan's default model.
    public var model = ""
    public var backgroundStatus: String?
    public var turnHint: String?
    public private(set) var history: [ChatMessage] = []
    public init() {}
    public var coordinateMode: CoordinateMode { .normalizedYX }
    public var displayName: String { "ChatGPT" }

    public func reset() { history.removeAll() }

    public func respond(to transcript: String, context: ScreenContext?, screenshots: [Data], extra: String?,
                        onText: @escaping (String) -> Void) async throws -> String {
        let past = history.suffix(8).map { "\($0.role == "user" ? "They said" : "You said"): \($0.content)" }.joined(separator: "\n")
        let text = (past.isEmpty ? "" : "<conversation>\n\(past)\n</conversation>\n")
            + "<screen>\n\(context?.promptText ?? "Screen: not available.")\n</screen>\n"
            + (extra.map { "<web_results>\n\($0)\n</web_results>\n" } ?? "")
            + "<agents>\n\(backgroundStatus ?? "No background agents are running or have run.")\n</agents>\n"
            + (turnHint.map { "<how_to_answer>\($0)</how_to_answer>\n" } ?? "")
            + "They said: \(transcript)"
        let system = TalkPrompt.full(memory: MemoryStore().promptText)
            + "\n\nYou are answering through Sidekick, a voice companion. Reply with the spoken answer only: do not run commands, read files or describe what you are doing."
        let reply = try await Codex.run(text, system: system, images: screenshots, model: model, onText: onText)
        history.append(.user(transcript))
        history.append(ChatMessage(role: "assistant", content: Directives.parse(reply, context: context, mode: .normalizedYX).spoken))
        if history.count > 16 { history.removeFirst(history.count - 16) }
        return reply
    }
}
