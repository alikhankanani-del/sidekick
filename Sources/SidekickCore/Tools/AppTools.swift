import AppKit
import ApplicationServices

enum Apps {
    static func running() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }
    }

    static func findRunning(_ name: String) -> NSRunningApplication? {
        let n = name.lowercased().replacingOccurrences(of: ".app", with: "")
        let apps = running()
        return apps.first { $0.localizedName?.lowercased() == n || $0.bundleIdentifier?.lowercased() == n }
            ?? apps.first { $0.localizedName?.lowercased().contains(n) == true }
    }

    /// Looks for an installed app by name in the standard folders.
    static func findInstalled(_ name: String) -> URL? {
        let n = name.lowercased().replacingOccurrences(of: ".app", with: "")
        if n.contains("."), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: n) { return url }
        let fm = FileManager.default
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                    "/Applications/Utilities", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
        var partial: URL?
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let base = String(item.dropLast(4)).lowercased()
                if base == n { return URL(fileURLWithPath: dir).appendingPathComponent(item) }
                if partial == nil, base.contains(n) { partial = URL(fileURLWithPath: dir).appendingPathComponent(item) }
            }
        }
        return partial
    }

    static func focusedWindowTitle(pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success,
              let w = win else { return nil }
        var title: CFTypeRef?
        AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &title)
        return title as? String
    }

    /// Plain-language verification for small models: lead with the fact that matters.
    static func launchReport(_ app: NSRunningApplication, verb: String) -> String {
        let name = app.localizedName ?? "The app"
        guard !app.isTerminated else { return "FAILED: \(name) quit right after launching." }
        let front = NSWorkspace.shared.frontmostApplication
        if app.isActive || front == app { return "SUCCESS: \(name) is \(verb) and is the frontmost app." }
        var s = "SUCCESS: \(name) is \(verb) and running."
        if front?.bundleIdentifier == "com.apple.UserNotificationCenter" || front?.bundleIdentifier == "com.apple.accessibility.universalAccessAuthWarn" {
            s += " A macOS system alert currently has focus, so it may be behind that alert; tell the user to answer the alert."
        } else if let f = front?.localizedName {
            s += " (\(f) is currently in front.)"
        }
        return s
    }

    static func describe(_ app: NSRunningApplication) -> String {
        var s = app.localizedName ?? "Unknown"
        if let b = app.bundleIdentifier { s += " (\(b))" }
        if let t = focusedWindowTitle(pid: app.processIdentifier), !t.isEmpty { s += " — window: \(quoted(t, 80))" }
        return s
    }
}

struct GetFrontmostAppTool: Tool {
    let name = "get_frontmost_app"
    let description = "Get the app the user is working in and its focused window title."
    let parameters = params()
    func risk(for args: ToolArgs) -> RiskLevel { .read }
    func summary(for args: ToolArgs) -> String { "Check the frontmost app" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        guard let pid = await context.host.targetAppPID(), let app = NSRunningApplication(processIdentifier: pid) else {
            return "No app is frontmost."
        }
        return "Frontmost app: " + Apps.describe(app)
    }
}

struct ListRunningAppsTool: Tool {
    let name = "list_running_apps"
    let description = "List the apps that are currently open."
    let parameters = params()
    func risk(for args: ToolArgs) -> RiskLevel { .read }
    func summary(for args: ToolArgs) -> String { "List open apps" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let names = Apps.running().compactMap(\.localizedName).sorted()
        return names.isEmpty ? "No apps are open." : "Open apps: " + names.joined(separator: ", ")
    }
}

struct OpenAppTool: Tool {
    let name = "open_app"
    let description = "Open (or switch to) an application by name, e.g. \"Safari\", \"Notes\", \"Calculator\"."
    let parameters = params(["name": prop("string", "Application name")], required: ["name"])
    func risk(for args: ToolArgs) -> RiskLevel { .low }
    func summary(for args: ToolArgs) -> String { "Open \((try? args.string("name")) ?? "app")" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let name = try args.string("name")
        if let app = Apps.findRunning(name) {
            app.activate()
            try await Task.sleep(nanoseconds: 400_000_000)
            await context.host.didActivate(pid: app.processIdentifier)
            return Apps.launchReport(app, verb: "already open")
        }
        guard let url = Apps.findInstalled(name) else {
            throw ToolError("No installed app named '\(name)' was found.")
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        // Verify: give it a moment to finish launching and check it is running.
        for _ in 0..<20 where !app.isFinishedLaunching { try await Task.sleep(nanoseconds: 150_000_000) }
        await context.host.didActivate(pid: app.processIdentifier)
        return Apps.launchReport(app, verb: "open")
    }
}

struct QuitAppTool: Tool {
    let name = "quit_app"
    let description = "Quit an open application (it may ask the user to save documents)."
    let parameters = params(["name": prop("string", "Application name")], required: ["name"])
    func risk(for args: ToolArgs) -> RiskLevel { .high }
    func summary(for args: ToolArgs) -> String { "Quit \((try? args.string("name")) ?? "app")" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let name = try args.string("name")
        guard let app = Apps.findRunning(name) else { throw ToolError("'\(name)' is not open.") }
        guard app.terminate() else { throw ToolError("macOS refused to quit \(name).") }
        for _ in 0..<20 where !app.isTerminated { try await Task.sleep(nanoseconds: 150_000_000) }
        return app.isTerminated ? "Quit \(app.localizedName ?? name)." : "Asked \(name) to quit; it is still open (it may be showing a save dialog)."
    }
}

struct OpenURLTool: Tool {
    let name = "open_url"
    let description = "Open a web address in the browser. Optionally choose the browser."
    let parameters = params([
        "url": prop("string", "http(s) URL, e.g. https://apple.com"),
        "browser": prop("string", "Optional browser", enumValues: ["Safari", "Google Chrome"]),
    ], required: ["url"])
    func risk(for args: ToolArgs) -> RiskLevel {
        guard let s = args.optionalString("url"), let url = try? URLPolicy.validate(s) else { return .low }
        return URLPolicy.risk(url)
    }
    func summary(for args: ToolArgs) -> String {
        let browser = args.optionalString("browser").map { " in \($0)" } ?? ""
        return "Open \(args.optionalString("url") ?? "URL")\(browser)"
    }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let url = try URLPolicy.validate(try args.string("url"))
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        if let browser = args.optionalString("browser"), let appURL = Apps.findInstalled(browser) {
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: cfg)
        } else {
            guard NSWorkspace.shared.open(url) else { throw ToolError("macOS could not open \(url.absoluteString).") }
        }
        try await Task.sleep(nanoseconds: 800_000_000)
        if let front = NSWorkspace.shared.frontmostApplication { await context.host.didActivate(pid: front.processIdentifier) }
        return "Opened \(url.absoluteString). Frontmost app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown")."
    }
}

struct WaitTool: Tool {
    let name = "wait"
    let description = "Wait a few seconds (max 5) for something to load."
    let parameters = params(["seconds": prop("number", "Seconds to wait, 0.5–5")], required: ["seconds"])
    func risk(for args: ToolArgs) -> RiskLevel { .read }
    func summary(for args: ToolArgs) -> String { "Wait \(args.optionalDouble("seconds") ?? 1)s" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let s = min(max(args.optionalDouble("seconds") ?? 1, 0.2), 5)
        try await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
        return "Waited \(s)s."
    }
}
