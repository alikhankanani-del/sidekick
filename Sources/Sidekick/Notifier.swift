import AppKit
import SwiftUI

/// A short notice (an agent finished, or needs your OK), shown as a small toast near the bottom of the screen.
struct NotchNote {
    var symbol: String
    var title: String
    var subtitle: String
    var tint: Color = .accentColor
    var compact = false
    var icon: NSImage? = nil
    var action: (() -> Void)? = nil
}

@MainActor
final class NotchController {
    func notify(_ note: NotchNote) {
        UtilityToast.show(note.subtitle.isEmpty ? note.title : "\(note.title): \(note.subtitle)", symbol: note.symbol)
    }
}

/// The borderless, focusable panel the Option-twice chat bar lives in.
final class NotchPanel: NSPanel {
    var onEscape: (() -> Void)?
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 40), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        EditingShortcuts.handle(event, in: self) || super.performKeyEquivalent(with: event)
    }
}
struct NotchShape: Shape {
    var top: CGFloat
    var bottom: CGFloat
    /// Floating island: a plain continuous rounded rectangle, no ears.
    var floating = false
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        if floating { return Path(roundedRect: r, cornerRadius: min(bottom, r.height / 2, r.width / 2), style: .continuous) }
        let b = min(bottom, (r.height - top) / 2, (r.width - 2 * top) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + top, y: r.minY + top), control: CGPoint(x: r.minX + top, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + top, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + top + b, y: r.maxY), control: CGPoint(x: r.minX + top, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - top - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - top, y: r.maxY - b), control: CGPoint(x: r.maxX - top, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - top, y: r.minY + top))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - top, y: r.minY))
        p.closeSubpath()
        return p
    }
}
/// Content comes in out of a soft blur, the way the Dynamic Island's does.
struct BlurFade: ViewModifier {
    let radius: CGFloat
    let opacity: Double
    func body(content: Content) -> some View { content.blur(radius: radius).opacity(opacity) }
}

extension AnyTransition {
    static var island: AnyTransition {
        .asymmetric(insertion: .modifier(active: BlurFade(radius: 10, opacity: 0), identity: BlurFade(radius: 0, opacity: 1))
                        .combined(with: .scale(scale: 0.94, anchor: .bottom)).animation(.easeOut(duration: 0.28).delay(0.06)),
                    removal: .modifier(active: BlurFade(radius: 6, opacity: 0), identity: BlurFade(radius: 0, opacity: 1)).animation(.easeIn(duration: 0.12)))
    }
}

struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// A hosting view that takes the first click even when its window is not key.
final class FirstClickHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
