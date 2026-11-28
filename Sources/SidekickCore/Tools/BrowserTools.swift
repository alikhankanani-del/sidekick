import AppKit

/// Reads the active browser tab through AppleScript (macOS asks the user for Automation permission once).
struct BrowserReadPageTool: Tool {
    let name = "browser_read_page"
    let description = "Get the URL, title and visible text of the active tab in Safari or Google Chrome."
    let parameters = params(["browser": prop("string", "Browser (default: whichever is frontmost or open)", enumValues: ["Safari", "Google Chrome"])])
    let returnsUntrustedContent = true
    func risk(for args: ToolArgs) -> RiskLevel { .read }
    func summary(for args: ToolArgs) -> String { "Read the current \(args.optionalString("browser") ?? "browser") tab" }

    static let bundleIDs = ["Safari": "com.apple.Safari", "Google Chrome": "com.google.Chrome"]

    // Fixed scripts: no model-provided text is ever interpolated into AppleScript.
    static let js = "document.body ? document.body.innerText.slice(0, 8000) : ''"
    static let scripts = [
        "Safari": """
        tell application "Safari"
          set d to front document
          set out to (URL of d) & linefeed & (name of d) & linefeed
          try
            set out to out & (do JavaScript "\(js)" in d)
          on error
            set out to out & "[page text unavailable: enable Safari › Settings › Advanced › Show features for web developers, then Develop › Allow JavaScript from Apple Events]"
          end try
          return out
        end tell
        """,
        "Google Chrome": """
        tell application "Google Chrome"
          set t to active tab of front window
          set out to (URL of t) & linefeed & (title of t) & linefeed
          try
            set out to out & (execute t javascript "\(js)")
          on error
            set out to out & "[page text unavailable: enable Chrome › View › Developer › Allow JavaScript from Apple Events]"
          end try
          return out
        end tell
        """,
    ]

    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let running = NSWorkspace.shared.runningApplications
        func isRunning(_ b: String) -> Bool { running.contains { $0.bundleIdentifier == Self.bundleIDs[b] } }
        let browser: String
        if let b = args.optionalString("browser"), Self.bundleIDs[b] != nil {
            browser = b
        } else if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                  let match = Self.bundleIDs.first(where: { $0.value == front })?.key {
            browser = match
        } else if let any = ["Safari", "Google Chrome"].first(where: isRunning) {
            browser = any
        } else {
            throw ToolError("Neither Safari nor Google Chrome is open.")
        }
        // Never launch a browser just to read it.
        guard isRunning(browser) else { throw ToolError("\(browser) is not open.") }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", Self.scripts[browser]!]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let reader = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }
        let deadline = Date().addingTimeInterval(15)
        while process.isRunning {
            if Task.isCancelled || Date() > deadline { process.terminate(); break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let data = await reader.value
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if msg.contains("-1743") || msg.lowercased().contains("not authorized") {
                throw ToolError("macOS blocked Sidekick from controlling \(browser). The user must allow it in System Settings › Privacy & Security › Automation.")
            }
            throw ToolError("Couldn't read \(browser): \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        let url = lines.first.map(String.init) ?? ""
        let title = lines.count > 1 ? String(lines[1]) : ""
        let text = lines.count > 2 ? String(lines[2]) : ""
        return "Browser: \(browser)\nURL: \(url)\nTitle: \(title)\n\n" + truncate(text, 5000)
    }
}
