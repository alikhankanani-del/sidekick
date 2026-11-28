import AppKit
import ApplicationServices

/// What the user has selected or is typing into, read when they start talking, and "write it where I am":
/// inserting text at their caret. Uses Accessibility first; browsers (where web text often isn't exposed) fall back
/// to a copy or paste through the clipboard, which is put back afterwards.
public enum FocusedText {
    /// Marks Sidekick's own synthetic key presses, so its event tap ignores them (they'd cancel hold-to-talk).
    public static let syntheticMarker: Int64 = 0x5344_4B4B
    /// While Sidekick borrows the clipboard (and puts it back), clipboard history ignores the changes.
    nonisolated(unsafe) public static var clipboardBusyUntil = Date.distantPast

    public struct Field: Sendable {
        /// Where to show the pointer while writing (the caret, or the field), CG space.
        public var frame: CGRect?
        public var selectedText: String?
        /// Accessibility can replace the selection directly (native text fields): no clipboard needed.
        public var canSetDirectly: Bool
        public var isTextField: Bool
    }

    static let browserIDs: Set<String> = [
        "com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser", "com.microsoft.edgemac",
        "org.mozilla.firefox", "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "com.google.Chrome.beta",
    ]

    public static func isBrowser(pid: pid_t) -> Bool {
        browserIDs.contains(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "")
    }

    static func focusedElement(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let v = AX.attr(app, kAXFocusedUIElementAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// The focused element of `pid`, if it's something you can type into.
    public static func field(pid: pid_t) -> Field? {
        guard Permissions.accessibility, let el = focusedElement(pid: pid) else { return nil }
        let role = AX.string(el, kAXRoleAttribute) ?? ""
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute as CFString, &settable)
        let hasRange = AX.attr(el, kAXSelectedTextRangeAttribute) != nil
        let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
        let isText = textRoles.contains(role) || (hasRange && role != "AXWebArea" && role != "AXStaticText")
        var frame = AX.frame(el)
        // The caret's own position is nicer than the whole field (a long document is one big text area).
        if let range = AX.attr(el, kAXSelectedTextRangeAttribute) {
            var bounds: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, range, &bounds) == .success,
               let b = bounds, CFGetTypeID(b) == AXValueGetTypeID() {
                var r = CGRect.zero
                AXValueGetValue(b as! AXValue, .cgRect, &r)
                if r.width >= 0, r.height > 2 { frame = CGRect(x: r.minX, y: r.minY, width: max(r.width, 2), height: r.height) }
            }
        }
        let selected = AX.string(el, kAXSelectedTextAttribute)
        // Web content claims settable selections but usually ignores the write, so only trust native fields.
        let native = !isBrowser(pid: pid)
        return Field(frame: frame, selectedText: selected, canSetDirectly: settable.boolValue && native && isText, isTextField: isText)
    }

    /// The text the user has highlighted in `pid`, if any. Browsers fall back to a quick ⌘C (clipboard restored).
    /// `allowCopy: false` skips the ⌘C fallback (e.g. when Sidekick's own text box has keyboard focus).
    public static func selectedText(pid: pid_t, allowCopy: Bool = true) async -> String? {
        if let s = field(pid: pid)?.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
        guard allowCopy, Permissions.accessibility, isBrowser(pid: pid) else { return nil }
        return await viaClipboard { press(8, flags: .maskCommand) }   // ⌘C
    }

    /// Inserts `text` at the caret in `pid` (replacing any selection). Returns false if nothing could take it.
    @discardableResult
    /// `paste: true` always goes through the clipboard: some apps (Electron ones such as Claude and ChatGPT) say the
    /// direct write worked and then ignore it.
    public static func insert(_ text: String, pid: pid_t, paste: Bool = false) async -> Bool {
        guard Permissions.accessibility else { return false }
        if !paste, let el = focusedElement(pid: pid), field(pid: pid)?.canSetDirectly == true,
           AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
            return true
        }
        // Paste: works in browsers, Google Docs and most editors. The clipboard is restored afterwards.
        let pb = NSPasteboard.general
        clipboardBusyUntil = Date().addingTimeInterval(2)
        let saved = snapshot(pb)
        pb.clearContents()
        pb.setString(text, forType: .string)
        press(9, flags: .maskCommand)   // ⌘V
        try? await Task.sleep(nanoseconds: 450_000_000)
        restore(saved, to: pb)
        return true
    }

    /// The element that has keyboard focus in `pid` right now, kept so it can be written to later even if focus moves.
    public static func focusedElementRef(pid: pid_t) -> AXUIElement? {
        Permissions.accessibility ? focusedElement(pid: pid) : nil
    }

    /// Replaces the text in a remembered box: the whole box, or (`whole: false`) just its selection. Tries
    /// Accessibility first, which doesn't care where keyboard focus is, and reads the box back to check the write
    /// landed (Electron and web boxes often say yes and ignore it). Otherwise it brings `pid` back to the front,
    /// focuses the box, and selects all and pastes, restoring the clipboard a second later.
    /// Returns whether it was written directly (true) or pasted (false).
    @MainActor @discardableResult
    public static func replace(_ text: String, pid: pid_t, element: AXUIElement?, whole: Bool) async -> Bool {
        let want = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func landed(_ el: AXUIElement) -> Bool {
            let raw = AX.string(el, kAXValueAttribute)
            RefineLog.write("  read back: \(RefineLog.short(raw))")
            guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return whole ? v == want : v.contains(want)
        }
        RefineLog.write("replace: target \(RefineLog.app(pid)) whole=\(whole) element=\(RefineLog.element(element)) \(RefineLog.permissions())")
        RefineLog.write("  frontmost=\(RefineLog.frontmost()) new text \(RefineLog.short(text))")
        if Permissions.accessibility, !isBrowser(pid: pid), let el = element ?? focusedElement(pid: pid) {
            if whole, let length = AX.string(el, kAXValueAttribute)?.utf16.count {
                // Select everything, then replace the selection: apps record that as an edit, so ⌘Z still works.
                var range = CFRange(location: 0, length: length)
                if let all = AXValueCreate(.cfRange, &range) {
                    let r = AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, all)
                    RefineLog.write("  AX select all (length \(length)): AXError \(r.rawValue)")
                }
            }
            let r1 = AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, text as CFString)
            RefineLog.write("  AX set selected text: AXError \(r1.rawValue)")
            if r1 == .success, landed(el) { RefineLog.write("  ✓ written via Accessibility"); return true }
            if whole {
                let r2 = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, text as CFString)
                RefineLog.write("  AX set value: AXError \(r2.rawValue)")
                if r2 == .success, landed(el) { RefineLog.write("  ✓ written via Accessibility (value)"); return true }
            }
        } else {
            RefineLog.write("  skipped Accessibility (trusted=\(Permissions.accessibility) browser=\(isBrowser(pid: pid)) element=\(RefineLog.element(element)))")
        }
        // Paste. Sidekick's own panels may hold keyboard focus even though the app still looks frontmost, so the
        // app is always brought back and its box re-focused before the keys go out.
        RefineLog.write("  fallback: paste")
        await giveKeyboardBack(to: pid)
        if let el = element {
            let r = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            RefineLog.write("  refocus box: AXError \(r.rawValue)")
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
        let pb = NSPasteboard.general
        clipboardBusyUntil = Date().addingTimeInterval(2)
        let saved = snapshot(pb)
        pb.clearContents()
        pb.setString(text, forType: .string)
        RefineLog.write("  frontmost at paste=\(RefineLog.frontmost()) key flags=\(CGEventSource.flagsState(.combinedSessionState).rawValue) pasteboard \(RefineLog.short(pb.string(forType: .string)))")
        if whole {
            press(0, flags: .maskCommand)   // ⌘A
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        press(9, flags: .maskCommand)   // ⌘V
        // Slow apps read the clipboard late; putting the old one back too soon pastes that instead.
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        if let el = element { RefineLog.write("  after paste: \(RefineLog.short(AX.string(el, kAXValueAttribute)))") }
        restore(saved, to: pb)
        return false
    }

    /// Hands keyboard focus back to `pid` after one of Sidekick's key panels (the refine chooser) took it. Such a panel
    /// leaves the other app looking frontmost while Sidekick keeps the keyboard, so a plain `activate()` of that app
    /// does nothing and ⌘A/⌘V (and whatever the user types next) go to Sidekick. Sidekick takes activation for a
    /// moment and gives it straight back, which moves the keyboard too.
    @MainActor
    public static func giveKeyboardBack(to pid: pid_t) async {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(nanoseconds: 30_000_000)
        if #available(macOS 14, *) {
            NSApp.yieldActivation(to: app)
            app.activate(from: .current, options: [])
        } else {
            app.activate(options: [])
        }
        for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        try? await Task.sleep(nanoseconds: 60_000_000)
        RefineLog.write("  keyboard handed back to \(RefineLog.app(pid)); frontmost=\(RefineLog.frontmost()) Sidekick active=\(NSApp.isActive)")
    }

    /// Runs `action` (a copy shortcut) and returns what it put on the clipboard, then puts the old clipboard back.
    public static func viaClipboard(waitMs: Int = 240, _ action: () -> Void) async -> String? {
        let pb = NSPasteboard.general
        clipboardBusyUntil = Date().addingTimeInterval(2)
        let saved = snapshot(pb)
        let before = pb.changeCount
        action()
        var waited = 0
        while pb.changeCount == before, waited * 40 < waitMs {
            try? await Task.sleep(nanoseconds: 40_000_000)
            waited += 1
        }
        RefineLog.write("  copy: clipboard \(pb.changeCount == before ? "unchanged" : "changed") after \(waited * 40) ms")
        guard pb.changeCount != before else { return nil }
        let copied = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        restore(saved, to: pb)
        return copied?.isEmpty == false ? copied : nil
    }

    public static func press(_ key: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down) else { continue }
            // Exact flags, so a talk key the user is still holding (⌃⌥) doesn't turn ⌘C into ⌃⌥⌘C.
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
            e.post(tap: .cghidEventTap)
        }
    }

    typealias Saved = [[NSPasteboard.PasteboardType: Data]]

    static func snapshot(_ pb: NSPasteboard) -> Saved {
        (pb.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t] = data } }
            return d
        }
    }

    static func restore(_ saved: Saved, to pb: NSPasteboard) {
        pb.clearContents()
        guard !saved.isEmpty else { return }
        pb.writeObjects(saved.map { dict in
            let item = NSPasteboardItem()
            for (t, data) in dict { item.setData(data, forType: t) }
            return item
        })
    }

    /// A short description of the Accessibility element under the mouse ("button “Insert”"), if there's one.
    public static func elementUnderMouse(_ p: CGPoint) -> String? {
        guard Permissions.accessibility else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &found) == .success, let el = found else { return nil }
        var pid: pid_t = 0
        // Sidekick's own pointer and captions aren't what they mean.
        if AXUIElementGetPid(el, &pid) == .success, pid == ProcessInfo.processInfo.processIdentifier { return nil }
        let role = (AX.string(el, kAXRoleDescriptionAttribute) ?? AX.string(el, kAXRoleAttribute) ?? "").replacingOccurrences(of: "AX", with: "")
        let label = AX.string(el, kAXTitleAttribute) ?? AX.string(el, kAXDescriptionAttribute)
            ?? (AX.attr(el, kAXValueAttribute) as? String) ?? AX.string(el, kAXHelpAttribute)
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        return "\(role) “\(label.prefix(160))”"
    }
}
