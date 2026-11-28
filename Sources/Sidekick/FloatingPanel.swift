import AppKit
import SwiftUI

/// A Spotlight-style panel: floats above other apps and takes keyboard focus
/// without activating Sidekick, so the user's app stays frontmost.
final class FloatingPanel: NSPanel {
    var onEscape: (() -> Void)?
    /// Where this panel remembers its size.
    private let sizeKey: String

    init<Content: View>(rootView: Content, size: NSSize = NSSize(width: 400, height: 520), minSize minimum: NSSize = NSSize(width: 360, height: 380),
                        sizeKey: String = "SidekickPanelSize") {
        self.sizeKey = sizeKey
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        minSize = minimum
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { standardWindowButton(b)?.isHidden = true }

        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.blendingMode = .behindWindow
        blur.state = .active
        let host = NSHostingView(rootView: rootView)
        host.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            host.topAnchor.constraint(equalTo: blur.topAnchor),
            host.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])
        contentView = blur

        // Size is remembered; position isn't, because the panel opens wherever the pointer is.
        if let saved = UserDefaults.standard.string(forKey: sizeKey) {
            let size = NSSizeFromString(saved)
            if size.width >= minimum.width, size.height >= minimum.height { setContentSize(size) }
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        EditingShortcuts.handle(event, in: self) || super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    /// Opens by growing out of the pointer: starts small at `origin` (AppKit point) and springs to full size
    /// beside it, kept on-screen.
    func pop(from origin: CGPoint) {
        UserDefaults.standard.set(NSStringFromSize(frame.size), forKey: sizeKey)
        let size = frame.size
        let screen = ScreenSpace.screen(containing: origin)
        let vf = screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
        // Prefer below-right of the pointer, flipping left/up near the edges.
        var x = origin.x + 18, y = origin.y - size.height - 12
        if x + size.width > vf.maxX - 8 { x = origin.x - size.width - 18 }
        if y < vf.minY + 8 { y = min(origin.y + 18, vf.maxY - size.height - 8) }
        x = min(max(x, vf.minX + 8), vf.maxX - size.width - 8)
        y = min(max(y, vf.minY + 8), vf.maxY - size.height - 8)
        let final = NSRect(x: x, y: y, width: size.width, height: size.height)
        let start = NSRect(x: origin.x - 20, y: origin.y - 14, width: 40, height: 28)
        alphaValue = 0
        setFrame(start, display: false)
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.26
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.25, 0.4, 1)   // slight overshoot, like a spring
            animator().setFrame(final, display: true)
            animator().alphaValue = 1
        }
    }

    /// Closes by shrinking back into the pointer.
    func shrink(to origin: CGPoint, completion: @escaping () -> Void) {
        UserDefaults.standard.set(NSStringFromSize(frame.size), forKey: sizeKey)
        let restore = frame
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().setFrame(NSRect(x: origin.x - 20, y: origin.y - 14, width: 40, height: 28), display: true)
            animator().alphaValue = 0
        }) { [weak self] in
            MainActor.assumeIsolated {
                self?.orderOut(nil)
                self?.setFrame(restore, display: false)   // so the next pop knows the real size
                self?.alphaValue = 1
                completion()
            }
        }
    }

    func positionNearTop() {
        let screen = ScreenSpace.mouseScreen
        guard let vf = screen?.visibleFrame else { return }
        setFrameOrigin(NSPoint(x: vf.midX - frame.width / 2, y: vf.maxY - frame.height - vf.height * 0.08))
    }

    /// Keeps the panel on-screen if a display was disconnected since the frame was saved.
    func ensureOnScreen() {
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { positionNearTop() }
    }
}

/// Sidekick is a menu-bar app with no Edit menu, and AppKit delivers ⌘V/⌘C/⌘X/⌘A/⌘Z to text fields
/// through the Edit menu. Panels that take typing route these shortcuts to the focused field themselves.
enum EditingShortcuts {
    static func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown else { return false }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard mods == .command || mods == [.command, .shift] else { return false }
        let action: Selector
        switch (event.charactersIgnoringModifiers?.lowercased(), mods.contains(.shift)) {
        case ("v", false): action = #selector(NSText.paste(_:))
        case ("c", false): action = #selector(NSText.copy(_:))
        case ("x", false): action = #selector(NSText.cut(_:))
        case ("a", false): action = #selector(NSText.selectAll(_:))
        case ("z", false): action = Selector(("undo:"))
        case ("z", true): action = Selector(("redo:"))
        default: return false
        }
        // Send to this panel's focused field directly: Sidekick is usually not the active app,
        // so the app-wide responder chain may not reach it.
        if let responder = window.firstResponder, responder.tryToPerform(action, with: window) { return true }
        return NSApp.sendAction(action, to: nil, from: window)
    }
}
