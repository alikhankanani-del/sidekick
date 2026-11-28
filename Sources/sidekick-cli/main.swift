import AppKit
import SidekickCore

// Headless runner for the agent, used for testing against the local model.
// Usage: sidekick-cli [--model qwen3:4b] [--folder PATH]... [--allow-low] [--think] "prompt"
// Approvals are asked on the terminal; with no terminal attached they are denied.

struct TerminalHost: InteractionHost {
    func prepareForInput() async {}
    func finishInput() async {}
    func setCapturing(_ active: Bool) async { if active { print("  [screen capture]") } }
    func targetAppPID() async -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    func didActivate(pid: pid_t) async {}
}

var model = "qwen3:4b"
var folders: [String] = []
var allowLow = false
var think = false
var promptParts: [String] = []
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    switch a {
    case "--model": model = it.next() ?? model
    case "--folder": if let f = it.next() { folders.append(f) }
    case "--allow-low": allowLow = true
    case "--think": think = true
    default: promptParts.append(a)
    }
}
let prompt = promptParts.joined(separator: " ")
guard !prompt.isEmpty else {
    print("usage: sidekick-cli [--model NAME] [--folder PATH] [--allow-low] [--think] \"prompt\"")
    exit(2)
}

let client = try OllamaClient()
if let i = CommandLine.arguments.firstIndex(of: "--speakable"), i + 1 < CommandLine.arguments.count {
    print(speakable(CommandLine.arguments[i + 1])); exit(0)
}

// --marks-test OUT.jpg: draws set-of-marks tags on a synthetic 2880x1800 "screen" to check their look and placement.
if let i = CommandLine.arguments.firstIndex(of: "--marks-test"), i + 1 < CommandLine.arguments.count {
    let w = 2880, h = 1800
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 0.95, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setFillColor(CGColor(gray: 0.82, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 520, height: h - 60))
    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let frames = [CGRect(x: 120, y: 4, width: 36, height: 18), CGRect(x: 20, y: 120, width: 220, height: 26), CGRect(x: 20, y: 150, width: 220, height: 26),
                  CGRect(x: 600, y: 200, width: 64, height: 48), CGRect(x: 700, y: 200, width: 64, height: 48), CGRect(x: 1300, y: 860, width: 120, height: 24)]
    for f in frames { ctx.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: f.minX * 2, y: CGFloat(h) - f.maxY * 2, width: f.width * 2, height: f.height * 2)) }
    let data = ScreenContextBuilder.encodeJPEG(ctx.makeImage()!, maxWidth: 1280, marks: frames.enumerated().map { ($0.offset + 1, $0.element) }, bounds: bounds)!
    try data.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    print("wrote \(data.count / 1024) KB")
    exit(0)
}

// --gemini: one Gemini talk turn using the key in $GEMINI_API_KEY (for testing the cloud path).
if CommandLine.arguments.contains("--gemini") {
    let brain = GeminiTalkBrain(client: GeminiClient(apiKey: ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? ""))
    do {
        let reply = try await brain.respond(to: prompt, context: nil, screenshots: [], extra: nil) { _ in }
        print("Gemini: \(reply)")
    } catch {
        print("error: \(error.localizedDescription) [\(error)]")
    }
    exit(0)
}

// --companion: run one voice-guidance turn (no tools) and print where the pointer would go.
// --sample-screen uses a fixed System Settings-like element list, to test the model's pointing choices
// on a machine where this terminal has no Accessibility/Screen Recording access.
if CommandLine.arguments.contains("--companion") {
    let context: ScreenContext
    if CommandLine.arguments.contains("--sample-screen") {
        let items: [(String, String, CGRect)] = [
            ("menu", "File", CGRect(x: 120, y: 4, width: 36, height: 18)),
            ("menu", "Edit", CGRect(x: 160, y: 4, width: 36, height: 18)),
            ("menu", "View", CGRect(x: 200, y: 4, width: 40, height: 18)),
            ("searchfield", "Search", CGRect(x: 230, y: 90, width: 180, height: 28)),
            ("button", "Wi-Fi", CGRect(x: 230, y: 160, width: 180, height: 26)),
            ("button", "Bluetooth", CGRect(x: 230, y: 190, width: 180, height: 26)),
            ("button", "Network", CGRect(x: 230, y: 220, width: 180, height: 26)),
            ("button", "Displays", CGRect(x: 230, y: 380, width: 180, height: 26)),
            ("button", "Wallpaper", CGRect(x: 230, y: 410, width: 180, height: 26)),
            ("button", "Desktop & Dock", CGRect(x: 230, y: 350, width: 180, height: 26)),
            ("button", "Privacy & Security", CGRect(x: 230, y: 470, width: 180, height: 26)),
            ("checkbox", "Dark", CGRect(x: 700, y: 200, width: 60, height: 60)),
            ("checkbox", "Light", CGRect(x: 620, y: 200, width: 60, height: 60)),
            ("text", "Appearance", CGRect(x: 600, y: 120, width: 120, height: 22)),
        ]
        context = ScreenContext(appName: "System Settings", windowTitle: "Appearance",
                                displayBounds: CGRect(x: 0, y: 0, width: 1440, height: 900), cursor: CGPoint(x: 700, y: 500),
                                elements: items.enumerated().map { ScreenElement(id: $0.offset + 1, role: $0.element.0, label: $0.element.1, frame: $0.element.2, source: .accessibility) },
                                notes: [])
    } else {
        context = await ScreenContextBuilder.capture(targetPID: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }
    print(context.promptText, "\n---")
    let brain = CompanionBrain(client: client, model: model)
    print("intent:", CompanionIntent.isActionRequest(prompt) ? "ACTION (agent)" : "GUIDANCE (point)")
    let t0 = Date()
    let reply = try await brain.respond(to: prompt, context: context) { _ in }
    let parsed = PointTag.parse(reply, context: context)
    print("raw: \(reply)\nspoken: \(parsed.spoken)")
    for t in parsed.targets { print("→ point at \"\(t.label)\" frame \(t.frame)") }
    print(String(format: "%.1fs", Date().timeIntervalSince(t0)))
    exit(0)
}
var config = AgentConfig(model: model)
config.think = think
config.askForLowRisk = !allowLow
let agent = Agent(client: client, config: config,
                  context: ToolContext(sandbox: PathSandbox(rootPaths: folders), host: TerminalHost()))
let interactive = isatty(STDIN_FILENO) != 0

agent.onEvent = { event in
    switch event {
    case .modelStep(let n): print("\n— step \(n)")
    case .textDelta(let t): print(t, terminator: ""); fflush(stdout)
    case .thinkingDelta: break
    case .toolStarted(_, let name, let summary, let risk): print("\n→ \(name) [\(risk.rawValue)]: \(summary)")
    case .toolFinished(_, let output, let isError): print((isError ? "✗ " : "✓ ") + output.prefix(600).replacingOccurrences(of: "\n", with: "\n  "))
    case .toolDenied(_, let name, _): print("⊘ denied \(name)")
    case .usage(let p, let o): print("\n  [tokens: prompt \(p), output \(o)]")
    }
}
agent.approve = { req in
    print("\n? Allow \(req.toolName): \(req.summary) (\(req.risk.rawValue)) [y/N] ", terminator: "")
    guard interactive else { print("n (non-interactive)"); return false }
    return readLine()?.lowercased().hasPrefix("y") == true
}

let start = Date()
let result = await agent.run(history: [.user(prompt)])
print("\n\n== \(result.reason.rawValue) in \(String(format: "%.1f", Date().timeIntervalSince(start)))s, \(result.newMessages.count) new messages")
exit(result.reason == .error ? 1 : 0)
