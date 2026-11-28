import Foundation
import SidekickCore

/// "Ask Claude …": hands one small job to the Claude Code CLI on this Mac (`claude -p`), with the smallest
/// model, no tools, no MCP servers, no saved session and a per-call spending cap. It runs on whatever the CLI is
/// signed in with: on a Claude subscription that's the plan's usage limits (no extra charge); on an API key it
/// would be billed, which is why the cap is tiny and the feature is off until the user turns it on.
enum ClaudeBridge {
    static let model = "claude-haiku-5-5"
    /// Hard ceiling per call if the CLI happens to be on API billing.
    static let maxBudgetUSD = "0.02"

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static var executable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var isInstalled: Bool { executable != nil }

    /// Runs one prompt and returns Claude's text. Throws a plain-English error (not signed in, timed out…).
    static func run(_ prompt: String, system: String, timeout: Double = 60) async throws -> String {
        guard let exe = executable else { throw Failure(message: "Claude Code isn't installed on this Mac.") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sidekick-claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let p = Process()
        p.executableURL = exe
        // An empty folder, no tools and no MCP: Claude can only write text back, never touch files or apps.
        p.currentDirectoryURL = dir
        p.arguments = ["-p", prompt, "--model", model, "--tools", "", "--no-session-persistence", "--strict-mcp-config",
                       "--setting-sources", "user", "--max-budget-usd", maxBudgetUSD, "--output-format", "json",
                       "--effort", "low", "--system-prompt", system]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let watchdog = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
            if p.isRunning { p.terminate() }
        }
        let data = await Task.detached { out.fileHandleForReading.readDataToEndOfFile() }.value
        p.waitUntilExit()
        watchdog.cancel()

        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw Failure(message: p.terminationReason == .uncaughtSignal ? "Claude took too long." : "Claude didn't answer. \(msg.prefix(160))")
        }
        let result = (obj["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if obj["is_error"] as? Bool == true {
            if ClaudeCodeError.isSignedOut(result) {
                throw Failure(message: "Claude Code isn't signed in. Open Terminal, run claude auth login and sign in with your Claude account, then ask again.")
            }
            throw Failure(message: "Claude couldn't do that: \(result.prefix(160))")
        }
        return result
    }

    /// "ask Claude to…", "have Claude write…", "Claude, …": the request, without the address.
    static func request(in text: String) -> String? {
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        let lead = ["hey sidekick ", "sidekick ", "okay ", "ok ", "so ", "please ", "can you ", "could you "]
        var t = lower
        var offset = 0
        for l in lead where t.hasPrefix(l) { t = String(t.dropFirst(l.count)); offset += l.count }
        for cue in ["ask claude to ", "ask claude ", "have claude ", "get claude to ", "let claude ", "tell claude to ", "claude, ", "claude "]
            where t.hasPrefix(cue) {
            let start = text.index(text.startIndex, offsetBy: offset + cue.count)
            let rest = String(text[start...]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            return rest.isEmpty ? nil : rest
        }
        return nil
    }
}
