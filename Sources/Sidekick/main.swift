import AppKit

// Claude Code runs `Sidekick --gate` before each background-agent tool call (see Gate).
if CommandLine.arguments.contains("--gate") { Gate.main() }

// Writing to a Claude Code process that has already quit must fail quietly, not end the app.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
