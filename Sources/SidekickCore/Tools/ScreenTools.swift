import AppKit
import ApplicationServices
import ScreenCaptureKit
import Vision

public enum Permissions {
    public static var accessibility: Bool { AXIsProcessTrusted() }
    public static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt that sends the user to Settings › Privacy › Accessibility.
    public static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public static func requestScreenRecording() { _ = CGRequestScreenCaptureAccess() }

    static func requireAccessibility() throws {
        guard AXIsProcessTrusted() else {
            throw ToolError("Accessibility permission is not granted, so Sidekick can't control the mouse/keyboard or read UI elements. The user must enable Sidekick in System Settings › Privacy & Security › Accessibility.")
        }
    }
}

/// Captures the main display (excluding Sidekick's own windows) and runs on-device OCR.
enum ScreenReader {
    struct Line {
        let text: String
        /// Global screen points, origin top-left of the main display (same space as clicks and AX).
        let frame: CGRect
        let confidence: Float
        var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
    }

    /// The display the mouse is on: that's where the user is looking.
    static func displayUnderMouse() -> CGDirectDisplayID {
        let mouse = CGEvent(source: nil)?.location ?? .zero
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        return CGGetDisplaysWithPoint(mouse, 1, &id, &count) == .success && count > 0 ? id : CGMainDisplayID()
    }

    static func capture(display wanted: CGDirectDisplayID? = nil, scale: Double = 2) async throws -> (CGImage, CGRect) {
        guard Permissions.screenRecording else {
            Permissions.requestScreenRecording()
            throw ToolError("Screen Recording permission is not granted. The user must enable Sidekick in System Settings › Privacy & Security › Screen & System Audio Recording, then reopen Sidekick.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let wantedID = wanted ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == wantedID }) ?? content.displays.first else {
            throw ToolError("No display found.")
        }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        // 1.5–2× points keeps OCR reliable on Retina screens without huge buffers (OCR time grows with pixels).
        cfg.width = min(Int(Double(display.width) * scale), 3840)
        cfg.height = Int(Double(cfg.width) * Double(display.height) / Double(display.width))
        cfg.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        return (image, CGDisplayBounds(display.displayID))
    }

    static func recognize(_ image: CGImage, bounds: CGRect) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { obs -> Line? in
            guard let cand = obs.topCandidates(1).first else { return nil }
            let b = obs.boundingBox  // normalized, origin bottom-left
            let frame = CGRect(x: bounds.minX + b.minX * bounds.width,
                               y: bounds.minY + (1 - b.maxY) * bounds.height,
                               width: b.width * bounds.width, height: b.height * bounds.height)
            return Line(text: cand.string, frame: frame, confidence: cand.confidence)
        }
        // Reading order: top-to-bottom, then left-to-right within a row.
        return lines.sorted { abs($0.center.y - $1.center.y) > 8 ? $0.center.y < $1.center.y : $0.center.x < $1.center.x }
    }
}

struct ReadScreenTool: Tool {
    let name = "read_screen"
    let description = "Read the text currently visible on the screen (on-device OCR). Each line has the (x,y) screen point of its center, usable with click."
    let parameters = params(["filter": prop("string", "Optional: only return lines containing this text")])
    let returnsUntrustedContent = true
    func risk(for args: ToolArgs) -> RiskLevel { .read }
    func summary(for args: ToolArgs) -> String { "Capture and read the screen" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        await context.host.setCapturing(true)
        let captured: (CGImage, CGRect)
        do { captured = try await ScreenReader.capture() } catch {
            await context.host.setCapturing(false)
            throw error
        }
        await context.host.setCapturing(false)
        var lines = try ScreenReader.recognize(captured.0, bounds: captured.1)
        if let f = args.optionalString("filter")?.lowercased() {
            lines = lines.filter { $0.text.lowercased().contains(f) }
        }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown"
        guard !lines.isEmpty else { return "Frontmost app: \(front). No text found on screen." }
        let body = lines.prefix(160).map { "(\(Int($0.center.x)),\(Int($0.center.y))) \($0.text)" }.joined(separator: "\n")
        return "Frontmost app: \(front). Screen \(Int(captured.1.width))x\(Int(captured.1.height)) points.\n" + body
    }
}

/// Accessibility elements found by the last `list_ui_elements` call, so the model can refer to them by number.
final class UIElementCache: @unchecked Sendable {
    static let shared = UIElementCache()
    private let lock = NSLock()
    private var elements: [Int: AXUIElement] = [:]

    func store(_ els: [AXUIElement]) {
        lock.lock(); defer { lock.unlock() }
        elements = Dictionary(uniqueKeysWithValues: els.enumerated().map { ($0.offset + 1, $0.element) })
    }

    func get(_ id: Int) -> AXUIElement? {
        lock.lock(); defer { lock.unlock() }
        return elements[id]
    }
}

enum AX {
    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    static func string(_ el: AXUIElement, _ name: String) -> String? {
        (attr(el, name) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        guard let p = attr(el, kAXPositionAttribute), let s = attr(el, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: pt, size: size)
    }

    static let interactiveRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXComboBox", "AXTab", "AXMenuItem", "AXSlider", "AXSearchField", "AXCell", "AXIncrementor",
    ]
}

struct ListUIElementsTool: Tool {
    let name = "list_ui_elements"
    let description = "List clickable/editable controls (buttons, fields, links) in the frontmost app's window with numbered ids and screen positions. Use press_element with an id, or click at the position."
    let parameters = params(["filter": prop("string", "Optional: only elements whose label contains this text")])
    let returnsUntrustedContent = true
    func risk(for args: ToolArgs) -> RiskLevel { .read }
    func summary(for args: ToolArgs) -> String { "Inspect the controls in the frontmost window" }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        try Permissions.requireAccessibility()
        guard let pid = await context.host.targetAppPID() else { throw ToolError("No frontmost app.") }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        let window: AXUIElement
        if let w = AX.attr(app, kAXFocusedWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() {
            window = w as! AXUIElement
        } else if let first = (AX.attr(app, kAXWindowsAttribute) as? [AXUIElement])?.first {
            window = first
        } else {
            throw ToolError("The frontmost app has no window that Accessibility can read.")
        }
        let filter = args.optionalString("filter")?.lowercased()
        var found: [(AXUIElement, String)] = []
        var visited = 0
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        while !queue.isEmpty, visited < 4000, found.count < 80 {
            try Task.checkCancellation()
            let (el, depth) = queue.removeFirst()
            visited += 1
            let role = AX.string(el, kAXRoleAttribute) ?? ""
            if AX.interactiveRoles.contains(role), let f = AX.frame(el), f.width > 1, f.height > 1 {
                let label = [AX.string(el, kAXTitleAttribute), AX.string(el, kAXDescriptionAttribute),
                             AX.string(el, kAXHelpAttribute), AX.string(el, "AXPlaceholderValue"),
                             (AX.attr(el, kAXValueAttribute) as? String).map { "value=" + quoted($0, 40) }]
                    .compactMap { $0 }.prefix(2).joined(separator: " · ")
                if filter == nil || label.lowercased().contains(filter!) {
                    let line = "\(role.dropFirst(2)) \(label.isEmpty ? "(unlabeled)" : label) @(\(Int(f.midX)),\(Int(f.midY)))"
                    found.append((el, line))
                }
            }
            if depth < 25, let kids = AX.attr(el, kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf: kids.prefix(200).map { ($0, depth + 1) })
            }
        }
        UIElementCache.shared.store(found.map(\.0))
        let title = AX.string(window, kAXTitleAttribute).map { " — " + quoted($0, 60) } ?? ""
        let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "app"
        guard !found.isEmpty else { return "\(appName)\(title): no interactive elements found." }
        return "\(appName)\(title):\n" + found.enumerated().map { "[\($0.offset + 1)] \($0.element.1)" }.joined(separator: "\n")
    }
}

struct PressElementTool: Tool {
    let name = "press_element"
    let description = "Press (activate) a control by its id from the last list_ui_elements call."
    let parameters = params(["id": prop("integer", "Element id from list_ui_elements")], required: ["id"])
    func risk(for args: ToolArgs) -> RiskLevel { .high }
    func summary(for args: ToolArgs) -> String {
        let id = Int(args.optionalDouble("id") ?? 0)
        if let el = UIElementCache.shared.get(id) {
            let label = AX.string(el, kAXTitleAttribute) ?? AX.string(el, kAXDescriptionAttribute) ?? "unlabeled"
            return "Press \((AX.string(el, kAXRoleAttribute) ?? "AX").dropFirst(2)) \(quoted(label)) [#\(id)]"
        }
        return "Press element #\(id)"
    }
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String {
        try Permissions.requireAccessibility()
        let id = Int(try args.double("id"))
        guard let el = UIElementCache.shared.get(id) else {
            throw ToolError("No element #\(id). Call list_ui_elements first.")
        }
        let err = AXUIElementPerformAction(el, kAXPressAction as CFString)
        if err == .success { return "Pressed element #\(id)." }
        // Some controls don't support AXPress; fall back to a real click at their center.
        guard let f = AX.frame(el) else { throw ToolError("Element #\(id) can't be pressed (AX error \(err.rawValue)).") }
        await context.host.prepareForInput()
        do {
            try await Input.click(at: CGPoint(x: f.midX, y: f.midY), double: false, right: false)
        } catch {
            await context.host.finishInput()
            throw error
        }
        await context.host.finishInput()
        return "Element #\(id) didn't support press; clicked its center at (\(Int(f.midX)),\(Int(f.midY))) instead."
    }
}
