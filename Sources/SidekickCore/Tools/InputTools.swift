import AppKit
import ApplicationServices

/// Synthetic mouse and keyboard events (requires Accessibility permission).
public enum Input {
    static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, "`": 50,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    static let modifierFlags: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand, "⌘": .maskCommand,
        "shift": .maskShift, "⇧": .maskShift,
        "option": .maskAlternate, "alt": .maskAlternate, "opt": .maskAlternate, "⌥": .maskAlternate,
        "ctrl": .maskControl, "control": .maskControl, "⌃": .maskControl,
        "fn": .maskSecondaryFn,
    ]

    /// Parses "cmd+shift+t" / "Return" / "ctrl+a".
    public static func parseChord(_ s: String) throws -> (CGKeyCode, CGEventFlags) {
        let parts = s.lowercased().replacingOccurrences(of: " ", with: "")
            .split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let keyName = parts.last, !keyName.isEmpty else { throw ToolError("Empty key combination.") }
        var flags: CGEventFlags = []
        for m in parts.dropLast() {
            guard let f = modifierFlags[m] else { throw ToolError("Unknown modifier '\(m)'. Use cmd, shift, option, ctrl.") }
            flags.insert(f)
        }
        guard let code = keyCodes[keyName] else { throw ToolError("Unknown key '\(keyName)'.") }
        return (code, flags)
    }

    static func post(_ e: CGEvent?) { e?.post(tap: .cghidEventTap) }

    public static func click(at p: CGPoint, double: Bool, right: Bool) async throws {
        try Permissions.requireAccessibility()
        let src = CGEventSource(stateID: .hidSystemState)
        let (down, up, button): (CGEventType, CGEventType, CGMouseButton) =
            right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        post(CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: button))
        try await Task.sleep(nanoseconds: 60_000_000)
        for n in 1...(double ? 2 : 1) {
            let d = CGEvent(mouseEventSource: src, mouseType: down, mouseCursorPosition: p, mouseButton: button)
            let u = CGEvent(mouseEventSource: src, mouseType: up, mouseCursorPosition: p, mouseButton: button)
            d?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            u?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            post(d); post(u)
            try await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    public static func press(_ code: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        let d = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
        let u = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
        d?.flags = flags
        u?.flags = flags
        post(d); post(u)
    }

    /// Types arbitrary Unicode text in small chunks, checking for cancellation (emergency stop) between them.
    public static func type(_ text: String) async throws {
        try Permissions.requireAccessibility()
        let src = CGEventSource(stateID: .hidSystemState)
        var buffer: [UniChar] = []
        func flush() {
            guard !buffer.isEmpty else { return }
            let d = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true)
            let u = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)
            d?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer)
            u?.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer)
            post(d); post(u)
            buffer.removeAll()
        }
        for ch in text {
            try Task.checkCancellation()
            if ch == "\n" || ch == "\r\n" {
                flush(); press(36, flags: [])
            } else if ch == "\t" {
                flush(); press(48, flags: [])
            } else {
                buffer.append(contentsOf: Array(String(ch).utf16))
                if buffer.count >= 16 { flush() } else { continue }
            }
            try await Task.sleep(nanoseconds: 12_000_000)
        }
        flush()
    }

    public static func scroll(dx: Int32, dy: Int32, at point: CGPoint?) throws {
        try Permissions.requireAccessibility()
        let src = CGEventSource(stateID: .hidSystemState)
        if let p = point {
            post(CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
        }
        post(CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
    }
}

struct ClickTool: Tool {
    let name = "click"
    let description = "Click at a screen point (x,y in points, origin top-left). Get coordinates from read_screen or list_ui_elements."
    let parameters = params([
        "x": prop("number", "X coordinate"),
        "y": prop("number", "Y coordinate"),
        "double": prop("boolean", "Double-click"),
        "right": prop("boolean", "Right-click"),
    ], required: ["x", "y"])
    func risk(for args: ToolArgs) -> RiskLevel { .high }
    func summary(for args: ToolArgs) -> String {
        let kind = args.bool("right", default: false) ? "Right-click" : (args.bool("double", default: false) ? "Double-click" : "Click")
        return "\(kind) at (\(Int(args.optionalDouble("x") ?? -1)), \(Int(args.optionalDouble("y") ?? -1)))"
    }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let p = CGPoint(x: try args.double("x"), y: try args.double("y"))
        let screen = CGDisplayBounds(CGMainDisplayID())
        let union = NSScreen.screens.reduce(screen) { $0.union(CGRect(x: $1.frame.minX, y: screen.height - $1.frame.maxY, width: $1.frame.width, height: $1.frame.height)) }
        guard union.contains(p) else { throw ToolError("(\(Int(p.x)),\(Int(p.y))) is off-screen. Screen is \(Int(screen.width))x\(Int(screen.height)).") }
        await context.host.prepareForInput()
        do {
            try await Input.click(at: p, double: args.bool("double", default: false), right: args.bool("right", default: false))
        } catch {
            await context.host.finishInput()
            throw error
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        await context.host.finishInput()
        return "Clicked at (\(Int(p.x)),\(Int(p.y))). Frontmost app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown"). Use read_screen to verify the result."
    }
}

struct TypeTextTool: Tool {
    let name = "type_text"
    let description = "Type text into the focused field of the frontmost app (click the field first if needed). Newlines press Return."
    let parameters = params(["text": prop("string", "Text to type")], required: ["text"])
    func risk(for args: ToolArgs) -> RiskLevel { .high }
    func summary(for args: ToolArgs) -> String { "Type \(quoted(args.optionalString("text") ?? "", 120))" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let text = try args.string("text")
        guard text.count <= 5000 else { throw ToolError("Text is too long (max 5000 characters).") }
        await context.host.prepareForInput()
        do { try await Input.type(text) } catch {
            await context.host.finishInput()
            throw error
        }
        await context.host.finishInput()
        return "Typed \(text.count) characters into \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "the frontmost app")."
    }
}

struct PressKeysTool: Tool {
    let name = "press_keys"
    let description = "Press a key or shortcut in the frontmost app, e.g. \"return\", \"cmd+t\", \"cmd+shift+n\", \"down\"."
    let parameters = params([
        "keys": prop("string", "Key combination"),
        "times": prop("integer", "How many times to press (default 1, max 20)"),
    ], required: ["keys"])
    func risk(for args: ToolArgs) -> RiskLevel { .high }
    func summary(for args: ToolArgs) -> String {
        let times = Int(args.optionalDouble("times") ?? 1)
        return "Press \(args.optionalString("keys") ?? "?")" + (times > 1 ? " ×\(times)" : "")
    }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        try Permissions.requireAccessibility()
        let keys = try args.string("keys")
        let (code, flags) = try Input.parseChord(keys)
        let times = min(max(Int(args.optionalDouble("times") ?? 1), 1), 20)
        await context.host.prepareForInput()
        for _ in 0..<times {
            if Task.isCancelled { break }
            Input.press(code, flags: flags)
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
        await context.host.finishInput()
        try Task.checkCancellation()
        return "Pressed \(keys)\(times > 1 ? " \(times) times" : ""). Frontmost app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown")."
    }
}

struct ScrollTool: Tool {
    let name = "scroll"
    let description = "Scroll the content under a point (or under the mouse)."
    let parameters = params([
        "direction": prop("string", "Direction", enumValues: ["up", "down", "left", "right"]),
        "amount": prop("integer", "Lines to scroll (default 5, max 50)"),
        "x": prop("number", "Optional X of the point to scroll at"),
        "y": prop("number", "Optional Y"),
    ], required: ["direction"])
    func risk(for args: ToolArgs) -> RiskLevel { .low }
    func summary(for args: ToolArgs) -> String { "Scroll \(args.optionalString("direction") ?? "down")" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        let dir = try args.string("direction").lowercased()
        let n = Int32(min(max(Int(args.optionalDouble("amount") ?? 5), 1), 50))
        let (dx, dy): (Int32, Int32) = switch dir {
        case "up": (0, n)
        case "down": (0, -n)
        case "left": (n, 0)
        case "right": (-n, 0)
        default: throw ToolError("direction must be up, down, left or right.")
        }
        var point: CGPoint?
        if let x = args.optionalDouble("x"), let y = args.optionalDouble("y") { point = CGPoint(x: x, y: y) }
        await context.host.prepareForInput()
        do { try Input.scroll(dx: dx, dy: dy, at: point) } catch {
            await context.host.finishInput()
            throw error
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
        await context.host.finishInput()
        return "Scrolled \(dir) \(n) lines."
    }
}
