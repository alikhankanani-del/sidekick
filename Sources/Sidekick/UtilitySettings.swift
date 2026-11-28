import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

// MARK: - Shared plumbing

extension Shortcut {
    static func util(_ code: Int, _ mods: Int) -> Shortcut { Shortcut(keyCode: UInt32(code), modifiers: UInt32(mods)) }
}

/// A borderless glass panel that can take typing. Esc calls `onEscape`; `onKey` sees key presses first
/// (arrows, Return, ⌘1…9) and returns true to swallow them.
final class UtilityPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onResignKey: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    init<Content: View>(size: NSSize, cornerRadius: CGFloat = 18, rootView: Content) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        animationBehavior = .utilityWindow

        let glass = NSVisualEffectView()
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.appearance = NSAppearance(named: .darkAqua)
        glass.maskImage = Self.roundedMask(cornerRadius)
        let host = NSHostingView(rootView: rootView.environment(\.colorScheme, .dark))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            host.topAnchor.constraint(equalTo: glass.topAnchor),
            host.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        contentView = glass
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == UInt16(kVK_Escape) { onEscape?(); return }
            if let onKey, onKey(event) { return }
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let onKey, onKey(event) { return true }
        return EditingShortcuts.handle(event, in: self) || super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    /// Shows the panel centred on the screen with the pointer, its top edge at `topFraction` of the screen height.
    func present(topFraction: CGFloat = 0.72) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            let top = vf.minY + vf.height * topFraction
            setFrameOrigin(NSPoint(x: vf.midX - frame.width / 2, y: min(top, vf.maxY - 8) - frame.height))
        }
        alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.14; animator().alphaValue = 1 }
    }

    /// Changes the height while keeping the top edge where it is.
    func setHeight(_ h: CGFloat) {
        guard abs(frame.height - h) > 0.5 else { return }
        var f = frame
        f.origin.y += f.height - h
        f.size.height = h
        setFrame(f, display: true)
    }

    static func roundedMask(_ r: CGFloat) -> NSImage {
        let edge = r * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }
}

/// A small "Copied" bubble near the bottom of the screen.
@MainActor
enum UtilityToast {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ text: String, symbol: String = "checkmark.circle.fill") {
        let view = HStack(spacing: 8) {
            Image(systemName: symbol).foregroundColor(.green)
            Text(text).lineLimit(2).foregroundColor(.white.opacity(0.9))
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Capsule().fill(Color(white: 0.08).opacity(0.94)))
        .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 0.8))
        .fixedSize()

        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .statusBar
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isReleasedWhenClosed = false
            panel = p
            return p
        }()
        p.contentView = host
        let mouse = NSEvent.mouseLocation
        let vf = (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
        p.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.minY + 80, width: size.width, height: size.height), display: true)
        p.alphaValue = 1
        p.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}

enum UtilClipboard {
    static func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    static func copy(png data: Data) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
        if let image = NSImage(data: data), let tiff = image.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }

    static func image() -> CGImage? {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first, let image = NSImage(contentsOf: url) {
            return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        guard let image = NSImage(pasteboard: pb) else { return nil }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

extension CGImage {
    var utilPNG: Data? {
        NSBitmapImageRep(cgImage: self).representation(using: .png, properties: [:])
    }
}

/// Runs a command-line tool off the main thread and returns its exit status.
@discardableResult
func runUtilityTool(_ path: String, _ args: [String]) async -> Int32 {
    await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
        do { try p.run() } catch { cont.resume(returning: -1) }
    }
}
