import AppKit
import ApplicationServices
import ImageIO
import UniformTypeIdentifiers

/// Something visible the companion can talk about and point at.
/// Frames are global screen points with the origin at the top-left of the main display
/// (the Core Graphics / Accessibility coordinate space).
public struct ScreenElement: Sendable, Equatable {
    public enum Source: String, Sendable { case accessibility, menuBar, text }
    public let id: Int
    public let role: String
    public let label: String
    public let frame: CGRect
    public let source: Source

    public init(id: Int, role: String, label: String, frame: CGRect, source: Source) {
        self.id = id
        self.role = role
        self.label = label
        self.frame = frame
        self.source = source
    }
}

/// One display as shown to the model ("Screen 1" is always the one with the mouse).
public struct CapturedScreen: Sendable, Equatable {
    public let number: Int
    /// Global screen points (CG space, origin top-left of the main display).
    public let bounds: CGRect
    public let hasMouse: Bool
    public init(number: Int, bounds: CGRect, hasMouse: Bool) {
        self.number = number
        self.bounds = bounds
        self.hasMouse = hasMouse
    }
}

/// A snapshot of what the user is looking at, taken when they start talking.
public struct ScreenContext: Sendable {
    public var appName: String
    public var windowTitle: String?
    /// Every captured display; screenshots are sent in this order.
    public var screens: [CapturedScreen]
    public var cursor: CGPoint
    public var elements: [ScreenElement]
    /// Why parts of the context are missing (e.g. a permission isn't granted), in plain words.
    public var notes: [String]
    /// Text the user had highlighted when they started talking.
    public var selectedText: String?
    /// Sharp images for questions that need careful reading (a test question, a maths problem): the focused window
    /// at the most detail the model takes, and a close-up around the pointer. Empty without Screen Recording.
    public var sharpImages: [Data] = []
    /// The Accessibility element under the mouse ("button “Insert”").
    public var underMouse: String?
    /// The area the mouse moved around while they were talking (they were showing you something), CG space.
    public var gestureArea: CGRect?

    /// The mouse's display (screen 1).
    public var displayBounds: CGRect { screens.first?.bounds ?? CGRect(x: 0, y: 0, width: 1440, height: 900) }

    public init(appName: String, windowTitle: String?, displayBounds: CGRect, cursor: CGPoint, elements: [ScreenElement],
                notes: [String], screens: [CapturedScreen]? = nil) {
        self.appName = appName
        self.windowTitle = windowTitle
        self.screens = screens ?? [CapturedScreen(number: 1, bounds: displayBounds, hasMouse: true)]
        self.cursor = cursor
        self.elements = elements
        self.notes = notes
    }

    public func element(_ id: Int) -> ScreenElement? { elements.first { $0.id == id } }
    public func screen(_ number: Int) -> CapturedScreen? { screens.first { $0.number == number } }
    public func screen(containing r: CGRect) -> CapturedScreen? {
        screens.first { $0.bounds.contains(CGPoint(x: r.midX, y: r.midY)) }
    }

    /// "top left", "center", … so the model can give spoken directions.
    public func region(of rect: CGRect) -> String {
        let b = screen(containing: rect)?.bounds ?? displayBounds
        let fx = (rect.midX - b.minX) / b.width, fy = (rect.midY - b.minY) / b.height
        let v = fy < 0.06 ? "menu bar" : (fy < 0.34 ? "top" : (fy < 0.67 ? "middle" : "bottom"))
        if v == "menu bar" { return fx < 0.5 ? "menu bar, left" : "menu bar, right" }
        let h = fx < 0.34 ? "left" : (fx < 0.67 ? "center" : "right")
        return v == "middle" && h == "center" ? "center" : "\(v) \(h)"
    }

    /// Compact listing for the prompt (~12 tokens per element).
    public var promptText: String {
        var s = "App in front: \(appName)"
        if let t = windowTitle, !t.isEmpty { s += " — window \"\(t.prefix(80))\"" }
        if screens.count > 1 {
            s += "\nScreens (screenshots in this order): " + screens.map {
                "Screen \($0.number)\($0.hasMouse ? " (mouse is here)" : "")"
            }.joined(separator: ", ")
        }
        s += "\nElements found on screen (number, kind, label, where; y/x are 0-1000 on that screen's screenshot):"
        if elements.isEmpty { s += "\n(none could be read)" }
        for e in elements {
            let sc = screen(containing: e.frame) ?? screens[0]
            let b = sc.bounds
            let ny = Int(((e.frame.midY - b.minY) / b.height * 1000).rounded()), nx = Int(((e.frame.midX - b.minX) / b.width * 1000).rounded())
            let where_ = screens.count > 1 ? "screen \(sc.number), " : ""
            s += "\n[\(e.id)] \(e.role) \"\(e.label.prefix(60))\" (\(where_)\(region(of: e.frame)), y\(ny) x\(nx))"
        }
        s += "\n" + pointerText
        if let sel = selectedText, !sel.isEmpty {
            s += "\nSelected text (they highlighted this; \"this\", \"it\" and \"that\" most likely mean it):\n«\(sel.prefix(2500))»"
        }
        if !notes.isEmpty { s += "\nNote: " + notes.joined(separator: " ") }
        return s
    }

    /// Just the basics, for questions that aren't about the screen: the app, the pointer and any selection.
    public var briefText: String {
        var s = "App in front: \(appName)"
        if let t = windowTitle, !t.isEmpty { s += " — window \"\(t.prefix(80))\"" }
        s += "\nNo screenshot or element list this time (the question didn't look like it was about the screen)."
        s += "\n" + pointerText
        if let sel = selectedText, !sel.isEmpty { s += "\nSelected text:\n«\(sel.prefix(2500))»" }
        return s
    }

    /// The same screen with at most `n` elements: up to half controls and menus, the rest on-screen text,
    /// each nearest the mouse first. Element numbers stay the same, so tags still resolve against the full context.
    public func trimmed(to n: Int) -> ScreenContext {
        guard elements.count > n else { return self }
        func near(_ list: [ScreenElement]) -> [ScreenElement] {
            list.sorted { hypot($0.frame.midX - cursor.x, $0.frame.midY - cursor.y) < hypot($1.frame.midX - cursor.x, $1.frame.midY - cursor.y) }
        }
        let controls = near(elements.filter { $0.source != .text }), texts = near(elements.filter { $0.source == .text })
        let c1 = controls.prefix(max(n / 2, n - texts.count))
        let keep = Set((c1 + texts.prefix(n - c1.count)).map(\.id))
        var c = self
        c.elements = elements.filter { keep.contains($0.id) }
        return c
    }

    /// Where the mouse is and what's under it, so "what is this?" means the thing they're pointing at.
    var pointerText: String {
        let sc = screen(containing: CGRect(origin: cursor, size: .zero)) ?? screens[0]
        func yx(_ p: CGPoint) -> String {
            let b = sc.bounds
            return "y\(Int(((p.y - b.minY) / b.height * 1000).rounded())) x\(Int(((p.x - b.minX) / b.width * 1000).rounded()))"
        }
        var s = "Their mouse pointer is at \(screens.count > 1 ? "screen \(sc.number), " : "")\(yx(cursor))"
        let near = elements.filter { $0.frame.insetBy(dx: -6, dy: -6).contains(cursor) }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            ?? elements.filter { hypot($0.frame.midX - cursor.x, $0.frame.midY - cursor.y) < 60 }
            .min { hypot($0.frame.midX - cursor.x, $0.frame.midY - cursor.y) < hypot($1.frame.midX - cursor.x, $1.frame.midY - cursor.y) }
        if let under = underMouse { s += ", over \(under)" } else if let near { s += ", on [\(near.id)] \"\(near.label.prefix(60))\"" }
        s += "."
        if let area = gestureArea {
            let inside = elements.filter { area.insetBy(dx: -8, dy: -8).contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.prefix(8)
            s += "\nWhile talking they moved the mouse around the area from \(yx(CGPoint(x: area.minX, y: area.minY))) to \(yx(CGPoint(x: area.maxX, y: area.maxY)))"
            s += inside.isEmpty ? "." : ", over: " + inside.map { "[\($0.id)] \"\($0.label.prefix(40))\"" }.joined(separator: ", ") + "."
        }
        return s
    }
}

public enum ScreenContextBuilder {
    /// Reads the frontmost app through Accessibility and the display under the mouse through OCR.
    /// Each source is optional, so the companion still works (with fewer elements) without a permission.
    public static func capture(targetPID: pid_t?, maxElements: Int = 70) async -> ScreenContext {
        await captureWithImage(targetPID: targetPID, maxElements: maxElements, wantImage: false).context
    }

    /// Active, non-mirrored displays: the mouse's first, then the one holding `window`, then the rest (max 3).
    static func displays(window: CGRect?) -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        ids = ids.filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
        let mouse = ScreenReader.displayUnderMouse()
        let windowDisplay = window.flatMap { w in ids.first { CGDisplayBounds($0).contains(CGPoint(x: w.midX, y: w.midY)) } }
        var ordered = [mouse]
        if let w = windowDisplay, w != mouse { ordered.append(w) }
        ordered += ids.filter { !ordered.contains($0) }
        return Array(ordered.prefix(3))
    }

    /// Reads the frontmost window through Accessibility and every display through OCR, plus one downscaled
    /// screenshot per display for vision models. Each source is optional (missing permissions just mean less).
    public static func captureWithImage(targetPID: pid_t?, maxElements: Int = 120, wantImage: Bool) async -> (context: ScreenContext, jpegs: [Data]) {
        let cursor = CGEvent(source: nil)?.location ?? .zero
        let app = targetPID.flatMap { NSRunningApplication(processIdentifier: $0) }
        var notes: [String] = []
        typealias Raw = (role: String, label: String, frame: CGRect, source: ScreenElement.Source)
        var menus: [Raw] = [], controls: [Raw] = [], texts: [Raw] = []
        var windowTitle: String?
        var scan: AXScanner.Result?

        if let pid = targetPID, Permissions.accessibility {
            scan = AXScanner.scan(pid: pid, limit: 90)
            windowTitle = scan?.windowTitle
        } else if !Permissions.accessibility {
            notes.append("Accessibility access is off, so buttons and menus can't be listed.")
        }
        let ids = displays(window: scan?.windowFrame)
        let mouseDisplay = ScreenReader.displayUnderMouse()
        let screens = ids.enumerated().map { CapturedScreen(number: $0.offset + 1, bounds: CGDisplayBounds($0.element), hasMouse: $0.element == mouseDisplay) }
        func onAScreen(_ r: CGRect) -> Bool {
            r.width >= 3 && r.height >= 3 && screens.contains { $0.bounds.contains(CGPoint(x: r.midX, y: r.midY)) }
        }

        if let scan {
            // Only what's actually visible: inside the window and on a display (the AX tree also holds
            // scrolled-away and hidden controls, which sent the pointer to the wrong place).
            let window = scan.windowFrame
            menus = scan.menuBar.filter { onAScreen($0.frame) }.map { ("menu", $0.label, $0.frame, .menuBar) }
            // Status icons on the right of the menu bar (battery, Wi-Fi, Control Center, menu-bar apps).
            menus += AXScanner.menuExtras().filter { onAScreen($0.frame) }.map { ("status icon", $0.label, $0.frame, .menuBar) }
            for el in scan.elements where onAScreen(el.frame) && (window?.insetBy(dx: -2, dy: -2).contains(CGPoint(x: el.frame.midX, y: el.frame.midY)) ?? true) {
                if controls.contains(where: { $0.label == el.label && $0.frame.intersection(el.frame).width * $0.frame.intersection(el.frame).height > 0.6 * el.frame.width * el.frame.height }) { continue }
                controls.append((el.role, el.label, el.frame, .accessibility))
                if controls.count >= 60 { break }
            }
        }

        var jpegs: [Data] = []
        var sharp: [Data] = []
        if Permissions.screenRecording {
            for id in ids {
                guard let captured = try? await ScreenReader.capture(display: id, scale: 1.5) else { continue }
                if wantImage, let jpeg = encodeJPEG(captured.0, maxWidth: 1280) { jpegs.append(jpeg) }
                if wantImage, sharp.isEmpty {
                    // On the display with the focused window (or else the pointer): the window, and a close-up.
                    let bounds = captured.1
                    let window = scan?.windowFrame.flatMap { $0.intersection(bounds).isNull ? nil : $0.intersection(bounds) }
                    if window != nil || bounds.contains(cursor) {
                        let area = window ?? bounds
                        if let w = encodeSharp(captured.0, region: area, bounds: bounds) { sharp.append(w) }
                        if area.contains(cursor) {
                            var zoom = CGRect(x: cursor.x - 500, y: cursor.y - 375, width: 1000, height: 750).intersection(area)
                            if zoom.width < 300 || zoom.height < 200 { zoom = area }
                            if zoom != area, let z = encodeSharp(captured.0, region: zoom, bounds: bounds) { sharp.append(z) }
                        }
                    }
                }
                guard let lines = try? ScreenReader.recognize(captured.0, bounds: captured.1) else { continue }
                for line in lines where line.confidence > 0.3 && line.text.count >= 2 && onAScreen(line.frame) {
                    // Skip text that is just the label of a control we already have.
                    let duplicate = controls.contains { $0.frame.insetBy(dx: -3, dy: -3).contains(line.center)
                        && ($0.label.lowercased().contains(line.text.lowercased().prefix(18)) || line.text.count < 4) }
                    if !duplicate { texts.append(("text", line.text, line.frame, .text)) }
                }
            }
        } else {
            notes.append("Screen Recording access is off, so the screen can't be seen.")
        }

        // Balanced budget: menus, then controls, and always room for on-screen text (most of what users ask about).
        let textBudget = max(maxElements - menus.prefix(30).count - controls.count, 40)
        let picked = Array(menus.prefix(30)) + controls + Array(texts.prefix(textBudget))
        // Number in reading order per screen, so nearby numbers are nearby on screen.
        func screenIndex(_ r: CGRect) -> Int { screens.firstIndex { $0.bounds.contains(CGPoint(x: r.midX, y: r.midY)) } ?? 0 }
        let ordered = picked.sorted { a, b in
            let sa = screenIndex(a.frame), sb = screenIndex(b.frame)
            if sa != sb { return sa < sb }
            return abs(a.frame.midY - b.frame.midY) > 10 ? a.frame.midY < b.frame.midY : a.frame.minX < b.frame.minX
        }
        let elements = ordered.prefix(maxElements).enumerated().map {
            ScreenElement(id: $0.offset + 1, role: $0.element.role, label: $0.element.label, frame: $0.element.frame, source: $0.element.source)
        }
        var context = ScreenContext(appName: app?.localizedName ?? "unknown app", windowTitle: windowTitle,
                                    displayBounds: screens.first?.bounds ?? .zero, cursor: cursor, elements: elements,
                                    notes: notes, screens: screens)
        context.underMouse = FocusedText.elementUnderMouse(cursor)
        context.sharpImages = sharp
        return (context, jpegs)
    }

    /// Part of a display's capture (`region` in screen points, like `bounds`) as a high-quality JPEG, no larger than
    /// the 1568-pixel long side vision models read at full detail, so small print stays legible.
    public static func encodeSharp(_ image: CGImage, region: CGRect, bounds: CGRect, maxSide: Int = 1568) -> Data? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let sx = CGFloat(image.width) / bounds.width, sy = CGFloat(image.height) / bounds.height
        let px = CGRect(x: (region.minX - bounds.minX) * sx, y: (region.minY - bounds.minY) * sy, width: region.width * sx, height: region.height * sy).integral
        guard let crop = image.cropping(to: px) else { return nil }
        let scale = min(1, CGFloat(maxSide) / CGFloat(max(crop.width, crop.height)))
        let w = max(Int(CGFloat(crop.width) * scale), 1), h = max(Int(CGFloat(crop.height) * scale), 1)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Downscaled JPEG for the vision model, with each element's number drawn at its spot ("set-of-marks"),
    /// so the model can match list numbers to what it sees instead of guessing from labels.
    public static func encodeJPEG(_ image: CGImage, maxWidth: Int, marks: [(Int, CGRect)] = [], bounds: CGRect = .zero) -> Data? {
        let w = min(image.width, maxWidth)
        let h = Int(Double(image.height) * Double(w) / Double(image.width))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        if !marks.isEmpty, bounds.width > 0 {
            let sx = CGFloat(w) / bounds.width, sy = CGFloat(h) / bounds.height
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 10, nil)
            for (id, frame) in marks {
                // Image space has its origin at the bottom-left.
                let r = CGRect(x: (frame.minX - bounds.minX) * sx, y: CGFloat(h) - (frame.maxY - bounds.minY) * sy,
                               width: frame.width * sx, height: frame.height * sy)
                ctx.setStrokeColor(CGColor(red: 1, green: 0.85, blue: 0, alpha: 0.75))
                ctx.setLineWidth(1)
                ctx.stroke(r)
                let attr = NSAttributedString(string: "\(id)", attributes: [.font: font, .foregroundColor: CGColor(gray: 0, alpha: 1)])
                let line = CTLineCreateWithAttributedString(attr)
                let tw = CTLineGetTypographicBounds(line, nil, nil, nil)
                let tag = CGRect(x: r.minX, y: min(r.maxY, CGFloat(h) - 11), width: CGFloat(tw) + 4, height: 11)
                ctx.setFillColor(CGColor(red: 1, green: 0.85, blue: 0, alpha: 0.95))
                ctx.fill(tag)
                ctx.textPosition = CGPoint(x: tag.minX + 2, y: tag.minY + 2)
                CTLineDraw(line, ctx)
            }
        }
        guard let out = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

/// Walks the Accessibility tree of an app's focused window and menu bar.
enum AXScanner {
    /// Menu-bar status items ("menu extras") from Control Center, SystemUIServer and menu-bar apps.
    static func menuExtras() -> [Found] {
        var found: [Found] = []
        let apps = NSWorkspace.shared.runningApplications.filter {
            ["com.apple.controlcenter", "com.apple.systemuiserver"].contains($0.bundleIdentifier ?? "") || $0.activationPolicy == .accessory
        }
        for app in apps.prefix(25) where app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            let el = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.15)
            guard let bar = AX.attr(el, "AXExtrasMenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID(),
                  let items = AX.attr(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            for item in items.prefix(12) {
                guard let f = AX.frame(item), f.width > 2, f.height > 2 else { continue }
                let label = AX.string(item, kAXDescriptionAttribute) ?? AX.string(item, kAXTitleAttribute)
                    ?? AX.string(item, kAXHelpAttribute) ?? app.localizedName ?? "status item"
                found.append(Found(role: "status icon", label: label, frame: f, element: item))
            }
        }
        return found
    }

    struct Found { let role: String; let label: String; let frame: CGRect; let element: AXUIElement }
    struct Result { var windowTitle: String?; var windowFrame: CGRect?; var menuBar: [Found]; var elements: [Found] }

    static func scan(pid: pid_t, limit: Int, filter: String? = nil) -> Result {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        var result = Result(windowTitle: nil, windowFrame: nil, menuBar: [], elements: [])

        if let bar = AX.attr(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
           let items = AX.attr(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] {
            for item in items.prefix(14) {
                if let title = AX.string(item, kAXTitleAttribute), title != "Apple", let f = AX.frame(item), f.width > 1 {
                    result.menuBar.append(Found(role: "menu", label: title, frame: f, element: item))
                }
            }
        }

        let window: AXUIElement
        if let w = AX.attr(app, kAXFocusedWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() {
            window = w as! AXUIElement
        } else if let first = (AX.attr(app, kAXWindowsAttribute) as? [AXUIElement])?.first {
            window = first
        } else {
            return result
        }
        result.windowTitle = AX.string(window, kAXTitleAttribute)
        result.windowFrame = AX.frame(window)
        let filter = filter?.lowercased()
        var visited = 0
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var head = 0
        while head < queue.count, visited < 4000, result.elements.count < limit {
            let (el, depth) = queue[head]
            head += 1
            visited += 1
            let role = AX.string(el, kAXRoleAttribute) ?? ""
            if AX.interactiveRoles.contains(role), let f = AX.frame(el), f.width > 1, f.height > 1 {
                let label = [AX.string(el, kAXTitleAttribute), AX.string(el, kAXDescriptionAttribute),
                             AX.string(el, kAXHelpAttribute), AX.string(el, "AXPlaceholderValue"),
                             (AX.attr(el, kAXValueAttribute) as? String).map { "value=" + quoted($0, 40) }]
                    .compactMap { $0 }.prefix(2).joined(separator: " · ")
                if filter == nil || label.lowercased().contains(filter!) {
                    let kind = String(role.dropFirst(2)).lowercased()
                    result.elements.append(Found(role: kind, label: label.isEmpty ? "(unlabeled)" : label, frame: f, element: el))
                }
            }
            if depth < 25, let kids = AX.attr(el, kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf: kids.prefix(200).map { ($0, depth + 1) })
            }
        }
        return result
    }
}

/// A place the companion should point at, resolved from the model's reply.
public struct PointTarget: Sendable, Equatable {
    public let frame: CGRect
    public let label: String
}

/// Removes markdown and emoji, which sound wrong when read aloud.
public func speakable(_ text: String) -> String {
    var s = MathSpeech.clean(text).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        .replacingOccurrences(of: "#", with: "")
    s = String(String.UnicodeScalarView(s.unicodeScalars.filter { u in
        !(u.properties.isEmojiPresentation || (u.properties.isEmoji && u.value > 0x2000) || u.value == 0xFE0F || u.value == 0x200D)
    }))
    s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    // Removing a tag can leave "toolbar ." — no space before punctuation, and no doubled punctuation.
    s = s.replacingOccurrences(of: #"\s+([.,!?;:)])"#, with: "$1", options: .regularExpression)
    s = s.replacingOccurrences(of: #"([(])\s+"#, with: "$1", options: .regularExpression)
    s = s.replacingOccurrences(of: #"([.!?])[.]+"#, with: "$1", options: .regularExpression)
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

public enum PointTag {
    /// Parses `[POINT:n]`, `[POINT:n:label]`, `[POINT:x,y:label]` and `[POINT:none]` tags.
    /// Returns the text with tags removed (what gets spoken) and the targets in order.
    /// Element numbers that aren't in the context are dropped, so the pointer only ever goes to real elements.
    public static func parse(_ text: String, context: ScreenContext?) -> (spoken: String, targets: [PointTarget]) {
        let pattern = #"\[\s*POINT\s*:\s*([^\]]*)\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return (text, []) }
        let ns = text as NSString
        var targets: [PointTarget] = []
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let body = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if body.lowercased() == "none" { continue }
            let parts = body.split(separator: ":", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
            let head = parts.first ?? ""
            let given = parts.count > 1 ? parts[1] : nil
            if let n = Int(head.trimmingCharacters(in: CharacterSet(charactersIn: "#"))), let el = context?.element(n) {
                targets.append(PointTarget(frame: el.frame, label: given ?? el.label))
            } else if head.contains(","), let ctx = context {
                // Raw coordinates: only accept them on a captured display, as a small target.
                let xy = head.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if xy.count == 2, ctx.screens.contains(where: { $0.bounds.contains(CGPoint(x: xy[0], y: xy[1])) }) {
                    targets.append(PointTarget(frame: CGRect(x: xy[0] - 12, y: xy[1] - 12, width: 24, height: 24), label: given ?? ""))
                }
            }
        }
        var spoken = regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        spoken = speakable(spoken)
        spoken = spoken.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return (spoken, Array(targets.prefix(3)))
    }
}
