import Foundation

/// Allowlist for `run_command`. Commands run directly (no shell, so no pipes, globs,
/// redirection or `$(…)`), and every path argument must be inside an approved folder.
public enum CommandPolicy {
    struct Rule {
        let executable: String
        /// Whether non-option arguments are file paths that must pass the sandbox.
        let takesPaths: Bool
        /// For grep-like commands: the first non-option argument is a pattern, not a path.
        var firstOperandIsPattern = false
        var maxOperands = 32
    }

    static let rules: [String: Rule] = [
        "date": Rule(executable: "/bin/date", takesPaths: false, maxOperands: 1),
        "cal": Rule(executable: "/usr/bin/cal", takesPaths: false, maxOperands: 2),
        "uptime": Rule(executable: "/usr/bin/uptime", takesPaths: false, maxOperands: 0),
        "whoami": Rule(executable: "/usr/bin/whoami", takesPaths: false, maxOperands: 0),
        "sw_vers": Rule(executable: "/usr/bin/sw_vers", takesPaths: false, maxOperands: 0),
        "uname": Rule(executable: "/usr/bin/uname", takesPaths: false, maxOperands: 0),
        "df": Rule(executable: "/bin/df", takesPaths: false, maxOperands: 0),
        "ls": Rule(executable: "/bin/ls", takesPaths: true),
        "wc": Rule(executable: "/usr/bin/wc", takesPaths: true),
        "head": Rule(executable: "/usr/bin/head", takesPaths: true),
        "tail": Rule(executable: "/usr/bin/tail", takesPaths: true),
        "du": Rule(executable: "/usr/bin/du", takesPaths: true),
        "file": Rule(executable: "/usr/bin/file", takesPaths: true),
        "stat": Rule(executable: "/usr/bin/stat", takesPaths: true),
        "grep": Rule(executable: "/usr/bin/grep", takesPaths: true, firstOperandIsPattern: true),
    ]

    public static var allowedCommands: [String] { rules.keys.sorted() }

    /// Options that change what a command does in unsafe ways (e.g. tail -f never exits).
    static let blockedOptions: [String: Set<String>] = [
        "tail": ["-f", "-F", "-r"],
        "date": ["-s"],   // would try to set the clock
    ]

    public struct Validated: Equatable {
        public let executable: URL
        public let arguments: [String]
        public let workingDirectory: URL?
    }

    public static func validate(command: String, arguments: [String], sandbox: PathSandbox) throws -> Validated {
        let name = command.trimmingCharacters(in: .whitespaces)
        guard let rule = rules[name] else {
            throw ToolError("'\(name)' is not an allowed command. Allowed: \(allowedCommands.joined(separator: ", ")).")
        }
        var operands = 0
        var sawPattern = false
        var checked: [String] = []
        for arg in arguments {
            guard !arg.contains("\0"), !arg.contains("\n") else { throw ToolError("Invalid characters in arguments.") }
            if arg.hasPrefix("-"), arg != "-" {
                if blockedOptions[name]?.contains(where: { arg.hasPrefix($0) }) == true {
                    throw ToolError("Option \(arg) isn't allowed for \(name).")
                }
                checked.append(arg)
                continue
            }
            operands += 1
            if rule.takesPaths {
                if rule.firstOperandIsPattern && !sawPattern {
                    sawPattern = true
                    checked.append(arg)
                    continue
                }
                checked.append(try sandbox.resolve(arg).path)
            } else {
                // date accepts a +FORMAT operand only; anything else could set the clock.
                if name == "date", !arg.hasPrefix("+") { throw ToolError("date only accepts a +FORMAT argument.") }
                checked.append(arg)
            }
        }
        guard operands <= rule.maxOperands else { throw ToolError("Too many arguments for \(name).") }
        if rule.takesPaths && sandbox.isEmpty {
            throw ToolError("\(name) needs an approved folder. Ask the user to add one in Settings › Safety.")
        }
        // Without explicit paths, path commands act on the working directory, so pin it to an approved folder.
        let cwd = sandbox.roots.first.map { URL(fileURLWithPath: $0) }
        return Validated(executable: URL(fileURLWithPath: rule.executable), arguments: checked, workingDirectory: cwd)
    }

    /// Runs a validated command with a timeout and a capped output size.
    public static func run(_ v: Validated, timeout: TimeInterval = 10, outputLimit: Int = 8000) async throws -> String {
        let process = Process()
        process.executableURL = v.executable
        process.arguments = v.arguments
        if let cwd = v.workingDirectory { process.currentDirectoryURL = cwd }
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "HOME": NSHomeDirectory()]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        process.standardInput = FileHandle.nullDevice
        try process.run()

        let reader = Task.detached { () -> Data in
            var data = Data()
            let handle = out.fileHandleForReading
            while let chunk = try? handle.read(upToCount: 4096), !chunk.isEmpty {
                if data.count < outputLimit * 4 { data.append(chunk) }
            }
            return data
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Task.isCancelled || Date() > deadline {
                process.terminate()
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        process.waitUntilExit()
        let data = await reader.value
        var text = String(decoding: data, as: UTF8.self)
        if Date() > deadline { text += "\n[stopped: exceeded \(Int(timeout))s timeout]" }
        try Task.checkCancellation()
        let status = process.terminationStatus
        return truncate(text.isEmpty ? "(no output, exit status \(status))" : text + (status == 0 ? "" : "\n[exit status \(status)]"), outputLimit)
    }
}

public enum URLPolicy {
    /// Only web links. Opening `file:`, custom app schemes, or `javascript:` is refused.
    public static func validate(_ text: String) throws -> URL {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else {
            throw ToolError("Only http(s) web addresses can be opened.")
        }
        return url
    }

    /// A URL that carries data (query string or fragment) could leak what's on screen, so it needs approval.
    public static func risk(_ url: URL) -> RiskLevel {
        let q = url.query ?? ""
        let f = url.fragment ?? ""
        return (q.isEmpty && f.isEmpty) ? .low : .high
    }
}
