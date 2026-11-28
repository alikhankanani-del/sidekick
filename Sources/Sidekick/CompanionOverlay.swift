import AppKit
import SidekickCore
import SwiftUI

enum CompanionMode: Equatable {
    case idle, resting, listening, thinking, speaking, pointing, acting, done, error
}

/// Everything the companion's SwiftUI view renders.
@MainActor
final class CompanionState: ObservableObject {
    @Published var mode: CompanionMode = .idle {
        didSet {
            // The stopwatch: runs while thinking, freezes on how long the answer took.
            if mode == .listening { workStart = nil; workSeconds = nil; typed = false }
            else if mode == .thinking { if workStart == nil { workStart = Date(); workSeconds = nil } }
            else if let start = workStart { workSeconds = Date().timeIntervalSince(start); workStart = nil }
        }
    }
    /// When the current answer started (the stopwatch is running).
    @Published var workStart: Date?
    /// How long the last answer took to start, once it did.
    @Published var workSeconds: Double?
    @Published var caption = ""
    /// The current question was typed into the top bar: its answer shows there, not in the bubble by the pointer.
    @Published var textOnly = false
    /// The current question was typed into the prompt box: the answer is typed out in the bubble, with no orb or
    /// thinking state.
    @Published var typed = false
    /// The whole answer so far, for places that show it as plain text (the chat at the top of the screen).
    /// `caption` is one sentence at a time while the voice is on.
    @Published var reply = ""
    /// The manual override: stops the voice and the current turn. Set by the controller.
    var onStop: (() -> Void)?
    /// Sidekick is thinking, talking, pointing or acting: there is something to stop.
    var isBusy: Bool { [.thinking, .speaking, .pointing, .acting].contains(mode) }
    /// How many characters of `caption` have been spoken so far (for live captions).
    @Published var spokenCount = 0
    /// The sentence before the current one, shown small and faded above it while speaking.
    @Published var previousCaption = ""
    /// Bumps when a new sentence starts, so the bubble can slide it in.
    @Published var captionID = 0
    @Published var showCaption = false
    @Published var level: Float = 0
    /// Direction of the companion's pointer tip, degrees clockwise from straight up.
    @Published var tipAngle: Double = -45
    @Published var bubbleOnLeft = false
    @Published var bubbleAbove = false
    @Published var wordPulse = false
    /// SF Symbol shown on the orb while acting (click, keyboard, …).
    @Published var badge: String?
    /// Short label shown in a blue pill while pointing ("save button").
    @Published var pointLabel: String?
    /// Bumped to play the hello animation (a pop and a soft ring) when Sidekick arrives.
    @Published var hello = 0
}

/// Converts between Core Graphics/AX screen space (origin top-left of the main display)
/// and AppKit screen space (origin bottom-left of the main display).
/// Always read live (never cached), so it stays right when a display is plugged in, unplugged, rearranged,
/// rotated or switched to another resolution or scale.
enum ScreenSpace {
    /// Height of the primary display (the one whose top-left is CG's origin). Read from Core Graphics so it is
    /// already correct before AppKit's screen-change notification arrives.
    static var mainHeight: CGFloat {
        let h = CGDisplayBounds(CGMainDisplayID()).height
        return h > 0 ? h : (NSScreen.screens.first?.frame.height ?? 900)
    }
    static func appKit(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: mainHeight - p.y) }
    static func appKit(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height) }
    /// The display holding `p` (AppKit space), or else the nearest one, so points in the gaps between
    /// displays of different sizes still land on a real screen instead of whichever screen has focus.
    static func screen(containing p: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        if let s = screens.first(where: { NSMouseInRect(p, $0.frame, false) }) { return s }
        return screens.min { distance(p, $0.frame) < distance(p, $1.frame) } ?? NSScreen.main
    }
    /// The display the pointer is on.
    static var mouseScreen: NSScreen? { screen(containing: NSEvent.mouseLocation) }
    /// Moves `p` onto the nearest display (with `margin` points to spare) if it is off every display.
    static func clamp(_ p: CGPoint, margin: CGFloat = 0) -> CGPoint {
        guard let f = screen(containing: p)?.frame.insetBy(dx: margin, dy: margin), !f.isEmpty else { return p }
        return CGPoint(x: min(max(p.x, f.minX), f.maxX), y: min(max(p.y, f.minY), f.maxY))
    }
    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }
}

/// A transparent, click-through, always-on-top panel that never takes focus.
final class OverlayPanel: NSPanel {
    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Moves the companion: follows the cursor with a soft spring, flies along bezier arcs to targets,
/// and draws highlight rings. The 60 Hz timer only runs while something is moving.
@MainActor
final class CompanionOverlay {
    let state = CompanionState()
    private let panel: OverlayPanel
    let annotations = AnnotationOverlay()
    private static let size = NSSize(width: 380, height: 260)
    private static let inset: CGFloat = 18   // pointer center distance from the panel corner
    /// Where the companion sits relative to the real cursor (below-right), so the two are never confused.
    private static let followOffset = CGPoint(x: 24, y: -27)

    private enum Motion { case following, flying, holding }
    private var motion: Motion = .following
    private var position: CGPoint = NSEvent.mouseLocation
    private var timer: Timer?
    private var lastTick = Date()
    private var lastMouseMove = Date()
    private var monitors: [Any] = []
    private var flight: (from: CGPoint, control: CGPoint, to: CGPoint, start: Date, duration: Double, done: CheckedContinuation<Void, Never>)?
    private(set) var isVisible = false
    /// Where the pointer is right now (AppKit screen space).
    var pointerPosition: CGPoint { position }
    /// While set, flights keep this tip angle instead of turning along the path (used when following text).
    private var fixedTipAngle: Double?

    init() {
        panel = OverlayPanel(size: Self.size)
        panel.contentView = NSHostingView(rootView: CompanionView(state: state))
        panel.contentView?.wantsLayer = true
        startTracking()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        // Moving onto a display with another scale (Retina ↔ external 1x) redraws the orb crisp at once.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeBackingPropertiesNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel.contentView?.needsLayout = true; self?.panel.contentView?.needsDisplay = true }
        }
    }

    /// A display was connected, disconnected, rearranged or changed resolution/scale. Every saved point may now
    /// be off-screen or on the wrong display: drop drawings made for the old layout, end any flight (its path
    /// was planned in the old layout), and go back to the cursor.
    private func screensChanged() {
        annotations.clear()
        if let f = flight { flight = nil; f.done.resume() }
        fixedTipAngle = nil
        state.pointLabel = nil
        motion = .following
        stopTimer()
        snapToCursor()
        // AppKit may send this before every display has settled (e.g. while waking an external monitor).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated { if self?.motion == .following { self?.snapToCursor() } }
        }
    }

    // MARK: Visibility

    /// Turned off in settings: nothing shows, nothing tracks the mouse, no timers run.
    private(set) var isSuspended = false

    /// Global mouse monitors need no permission; they wake the follower only when the mouse moves.
    private func startTracking() {
        guard monitors.isEmpty else { return }
        let handler: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.mouseMoved() } }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged], handler: handler) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { e in handler(e); return e }) { monitors.append(l) }
    }

    /// Fully stops the companion: removes the window at once, the mouse trackers and the follow timer,
    /// and drops the view so its animations stop. `resume()` builds it again.
    func suspend() {
        isSuspended = true
        isVisible = false
        if let f = flight { f.done.resume(); flight = nil }
        motion = .following
        stopTimer()
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        annotations.clear()
        panel.alphaValue = 0
        panel.orderOut(nil)
        panel.contentView = nil
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        panel.contentView = NSHostingView(rootView: CompanionView(state: state))
        panel.contentView?.wantsLayer = true
        startTracking()
    }

    func show() {
        guard !isVisible, !isSuspended else { return }
        isVisible = true
        snapToCursor()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 1 }
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        annotations.clear()
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.35; panel.animator().alphaValue = 0 }) { [weak self] in
            MainActor.assumeIsolated { if self?.isVisible == false { self?.panel.orderOut(nil) } }
        }
    }

    private func snapToCursor() {
        position = followTarget()
        layoutPanel()
    }

    // MARK: Following

    private func followTarget() -> CGPoint {
        let m = NSEvent.mouseLocation
        // Kept on the cursor's display, so it never ends up hidden past the edge or on the neighbouring screen.
        guard let f = ScreenSpace.screen(containing: m)?.frame else { return CGPoint(x: m.x + Self.followOffset.x, y: m.y + Self.followOffset.y) }
        return CGPoint(x: min(m.x + Self.followOffset.x, f.maxX - 6), y: max(m.y + Self.followOffset.y, f.minY + 6))
    }

    func mouseMoved() {
        lastMouseMove = Date()
        if state.mode == .resting { state.mode = .idle }
        guard isVisible, motion == .following else { return }
        startTimer()
    }

    private func startTimer() {
        guard timer == nil else { return }
        lastTick = Date()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let now = Date()
        let dt = min(now.timeIntervalSince(lastTick), 0.05)
        lastTick = now
        switch motion {
        case .following:
            let target = followTarget()
            // Exponential smoothing = critically damped spring: trails the cursor slightly, never overshoots.
            let k = 1 - exp(-dt * 16)
            position.x += (target.x - position.x) * k
            position.y += (target.y - position.y) * k
            let dist = hypot(target.x - position.x, target.y - position.y)
            // Tip points back at the real cursor (up-left of the companion).
            state.tipAngle = smoothAngle(state.tipAngle, toward: angle(from: position, to: NSEvent.mouseLocation), rate: k)
            if dist < 0.4 {
                position = target
                stopTimer()
            }
        case .flying:
            guard let f = flight else { motion = .holding; break }
            let raw = min(now.timeIntervalSince(f.start) / f.duration, 1)
            let t = raw < 0.5 ? 2 * raw * raw : 1 - pow(-2 * raw + 2, 2) / 2   // ease in-out
            let u = 1 - t
            position = CGPoint(x: u * u * f.from.x + 2 * u * t * f.control.x + t * t * f.to.x,
                               y: u * u * f.from.y + 2 * u * t * f.control.y + t * t * f.to.y)
            // Tip follows the arc's tangent so it looks like it's heading somewhere.
            let tangent = CGPoint(x: 2 * u * (f.control.x - f.from.x) + 2 * t * (f.to.x - f.control.x),
                                  y: 2 * u * (f.control.y - f.from.y) + 2 * t * (f.to.y - f.control.y))
            if let fixed = fixedTipAngle { state.tipAngle = fixed } else if hypot(tangent.x, tangent.y) > 1 { state.tipAngle = angle(from: .zero, to: tangent) }
            if raw >= 1 {
                flight = nil
                motion = .holding
                stopTimer()
                f.done.resume()
            }
        case .holding:
            stopTimer()
        }
        layoutPanel()
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// Degrees clockwise from "up" for a vector in AppKit space (y up).
    private func angle(from a: CGPoint, to b: CGPoint) -> Double {
        atan2(Double(b.x - a.x), Double(b.y - a.y)) * 180 / .pi
    }

    private func smoothAngle(_ current: Double, toward target: Double, rate: Double) -> Double {
        var delta = (target - current).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 } else if delta < -180 { delta += 360 }
        return current + delta * rate
    }

    /// Places the panel so the orb sits at `position`, flipping the caption away from screen edges.
    private func layoutPanel() {
        let size = Self.size
        if let vf = ScreenSpace.screen(containing: position)?.visibleFrame {
            let left = position.x + size.width - Self.inset > vf.maxX
            let above = position.y - size.height + Self.inset < vf.minY
            if left != state.bubbleOnLeft { state.bubbleOnLeft = left }
            if above != state.bubbleAbove { state.bubbleAbove = above }
        }
        let ax = state.bubbleOnLeft ? size.width - Self.inset : Self.inset
        let ayFromTop = state.bubbleAbove ? size.height - Self.inset : Self.inset
        panel.setFrameOrigin(NSPoint(x: (position.x - ax).rounded(), y: (position.y - (size.height - ayFromTop)).rounded()))
    }

    // MARK: Flights and pointing

    /// Flies along a curved path to an AppKit-space point.
    func fly(to destination: CGPoint, quick: Bool = false) async {
        guard !isSuspended else { return }
        stopTimer()
        if let pending = flight { pending.done.resume(); flight = nil }
        let from = position
        let dist = hypot(destination.x - from.x, destination.y - from.y)
        guard dist > 2 else { position = destination; layoutPanel(); motion = .holding; return }
        // Control point lifted perpendicular to the path, for a natural arc.
        let mid = CGPoint(x: (from.x + destination.x) / 2, y: (from.y + destination.y) / 2)
        let lift = min(dist * 0.25, 160)
        let nx = -(destination.y - from.y) / dist, ny = (destination.x - from.x) / dist
        let control = CGPoint(x: mid.x + nx * lift * (ny >= 0 ? 1 : -1), y: mid.y + abs(ny * lift) + lift * 0.3)
        let duration = quick ? min(max(dist / 3000, 0.32), 0.6) : min(max(dist / 1500, 0.45), 1.0)
        motion = .flying
        await withCheckedContinuation { c in
            flight = (from, control, destination, Date(), duration, c)
            startTimer()
        }
    }

    /// Flies to a target (CG/AX screen space) and parks with its tip touching the element's corner,
    /// like a second cursor pointing at it. The label appears in a pill beside it.
    func point(at frameCG: CGRect, label: String) async {
        let r = ScreenSpace.appKit(frameCG)
        let center = CGPoint(x: r.midX, y: r.midY)
        // Just below the element, a little right of its middle, outside the doodle circle, tip aimed at it.
        // Flip above it near the bottom of the screen, and keep it on-screen at the sides.
        var spot = CGPoint(x: r.midX + min(r.width * 0.5, 14), y: r.minY - 18)
        if let vf = ScreenSpace.screen(containing: center)?.frame {
            if spot.y < vf.minY + 24 { spot.y = r.maxY + 18 }
            spot.x = min(max(spot.x, vf.minX + 14), vf.maxX - 14)
            spot.y = min(max(spot.y, vf.minY + 14), vf.maxY - 14)
        }
        state.pointLabel = nil
        await fly(to: spot)
        state.tipAngle = angle(from: spot, to: center)
        state.pointLabel = label.isEmpty ? nil : label
    }

    /// Walkthrough pointing: land at the start of a line of text, then glide along it while it's being read.
    func trace(alongCG frameCG: CGRect, label: String, seconds: Double) async {
        let r = ScreenSpace.appKit(frameCG)
        let y = r.minY - 10
        let startX = r.minX + min(16, r.width * 0.1), endX = r.maxX - min(16, r.width * 0.1)
        state.pointLabel = nil
        await fly(to: CGPoint(x: startX, y: y))
        state.tipAngle = -10   // tip up toward the text, a little left, like following with a finger
        guard !Task.isCancelled else { return }
        await glide(to: CGPoint(x: endX, y: y), seconds: max(seconds - 0.5, 0.6))
    }

    /// A slow, straight, steady move (no arc), used to follow a line of text.
    func glide(to destination: CGPoint, seconds: Double) async {
        stopTimer()
        if let pending = flight { pending.done.resume(); flight = nil }
        motion = .flying
        fixedTipAngle = -10
        defer { fixedTipAngle = nil }
        await withCheckedContinuation { c in
            // A control point on the straight line keeps the bezier flat; easing makes it feel deliberate.
            let mid = CGPoint(x: (position.x + destination.x) / 2, y: (position.y + destination.y) / 2)
            flight = (position, mid, destination, Date(), seconds, c)
            startTimer()
        }
        state.tipAngle = -10
    }

    /// Hand-drawn circle over a CG-space rect. It fades by itself after a few seconds unless `pinned`
    /// ("Do it with me" keeps it up until the click).
    func draw(_ shape: Directive.Shape, aroundCG frameCG: CGRect, pinned: Bool = false) {
        guard !isSuspended else { return }
        annotations.draw(shape, around: ScreenSpace.appKit(frameCG), lifetime: pinned ? nil : 6)
    }

    /// True while the pointer is beside the cursor (not off pointing at something).
    var isFollowingCursor: Bool { motion == .following }

    func ripple(atCG frameCG: CGRect) {
        annotations.ripple(at: ScreenSpace.appKit(frameCG))
    }

    func clearHighlight() {
        annotations.clear()
        state.pointLabel = nil
    }

    func returnToCursor() async {
        state.pointLabel = nil
        await fly(to: followTarget())
        motion = .following
        startTimer()
    }

    func cancelMotion() {
        if let f = flight { f.done.resume(); flight = nil }
        annotations.clear()
        state.pointLabel = nil
        motion = .following
        startTimer()
    }

    /// Debug aid: draws the overlay windows at their real screen positions onto a canvas the size of the
    /// main display (no Screen Recording permission needed). Optional `marks` are CG-space rects to outline in red.
    func debugComposite(to url: URL, marks: [CGRect] = []) {
        guard let screen = NSScreen.screens.first else { return }
        let size = screen.frame.size
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(white: 0.93, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        NSColor.systemRed.setStroke()
        for m in marks {
            let r = ScreenSpace.appKit(m)
            let p = NSBezierPath(rect: r)
            p.setLineDash([4, 3], count: 2, phase: 0)
            p.stroke()
        }
        for window in annotations.windows + [panel] where window.isVisible && window.alphaValue > 0.01 {
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let img = NSImage(size: view.bounds.size)
            img.addRepresentation(rep)
            img.draw(in: window.frame)
        }
        // Mark the real cursor position as a small black cross for reference.
        let m = NSEvent.mouseLocation
        NSColor.black.setStroke()
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: m.x - 6, y: m.y)); cross.line(to: NSPoint(x: m.x + 6, y: m.y))
        cross.move(to: NSPoint(x: m.x, y: m.y - 6)); cross.line(to: NSPoint(x: m.x, y: m.y + 6))
        cross.stroke()
        image.unlockFocus()
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    /// The launch entrance: shoots in from off the top corner of the screen, whips to the cursor in one fast arc,
    /// lands with a ring and a flick of the tip. No words.
    func arrive() async {
        let m = NSEvent.mouseLocation
        let screen = ScreenSpace.screen(containing: m)?.frame ?? NSScreen.main?.frame ?? .zero
        let fromRight = m.x < screen.midX
        position = CGPoint(x: fromRight ? screen.maxX + 60 : screen.minX - 60, y: screen.maxY - 40)
        guard !isSuspended else { return }
        isVisible = true
        state.showCaption = false
        state.mode = .idle
        layoutPanel()
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        await fly(to: followTarget(), quick: true)
        state.hello += 1
        let base = state.tipAngle
        for (angle, pause) in [(base + 34, 0.12), (base - 16, 0.12), (base, 0.16)] {
            withAnimation(.spring(response: 0.16, dampingFraction: 0.5)) { state.tipAngle = angle }
            try? await Task.sleep(nanoseconds: UInt64(pause * 1e9))
        }
        motion = .following
        startTimer()
    }

    /// The arrival: pops in beside the cursor with a ring, then a little wave of the tip, like a nod hello.
    func greet() async {
        show()
        state.mode = .idle
        state.hello += 1
        let base = state.tipAngle
        for (angle, pause) in [(base + 28, 0.16), (base - 22, 0.16), (base + 14, 0.14), (base, 0.2)] {
            withAnimation(.spring(response: 0.18, dampingFraction: 0.55)) { state.tipAngle = angle }
            try? await Task.sleep(nanoseconds: UInt64(pause * 1e9))
        }
    }

    /// Lets the idle animation rest after a while without mouse movement (saves CPU/GPU).
    func restIfIdle() {
        guard !isSuspended else { return }
        if state.mode == .idle, Date().timeIntervalSince(lastMouseMove) > 20 { state.mode = .resting }
    }
}

// MARK: - Companion view

/// The pointer's coral red, also used for its waveform, spinner, labels and drawings.
/// The companion's colour, set in the Sidekick app.
@MainActor var companionAccent: Color { CompanionLook.shared.color }

/// How the companion looks: its colour, the pointer's size, the bubble's style and the caption's text size.
@MainActor
final class CompanionLook: ObservableObject {
    static let shared = CompanionLook()
    static let defaultHex = "FF524F"
    static let swatches = ["FF524F", "FF8A3D", "FFD23F", "3DDC84", "2FD3E0", "3D7BFF", "9B6BFF", "FF5FA2", "F2F2F2"]
    enum Bubble: String, CaseIterable, Identifiable {
        case dark, glass, tinted
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }
    private let d = UserDefaults.standard
    @Published var hex: String { didSet { d.set(hex, forKey: "companion.color") } }
    @Published var pointerScale: Double { didSet { d.set(pointerScale, forKey: "companion.scale") } }
    @Published var bubble: Bubble { didSet { d.set(bubble.rawValue, forKey: "companion.bubble") } }
    @Published var textSize: Double { didSet { d.set(textSize, forKey: "companion.textSize") } }
    private init() {
        hex = d.string(forKey: "companion.color") ?? Self.defaultHex
        pointerScale = d.object(forKey: "companion.scale") as? Double ?? 1
        bubble = Bubble(rawValue: d.string(forKey: "companion.bubble") ?? "") ?? .dark
        textSize = d.object(forKey: "companion.textSize") as? Double ?? 13.5
    }
    var color: Color { Color(hex: hex) ?? Color(red: 1, green: 0x52 / 255, blue: 0x4F / 255) }
    /// The bubble's fill for the chosen style.
    var bubbleFill: AnyShapeStyle {
        switch bubble {
        case .dark: return AnyShapeStyle(Color(white: 0.08).opacity(0.94))
        case .glass: return AnyShapeStyle(Color(white: 0.12).opacity(0.62))
        case .tinted: return AnyShapeStyle(LinearGradient(colors: [color.opacity(0.42), Color(white: 0.07).opacity(0.94)], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }
}

extension Color {
    /// "FF524F" or "#FF524F".
    init?(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    /// "RRGGBB" in sRGB.
    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return String(format: "%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}

struct CompanionView: View {
    @ObservedObject var state: CompanionState
    @ObservedObject private var look = CompanionLook.shared

    var body: some View {
        let alignment: Alignment = state.bubbleOnLeft ? (state.bubbleAbove ? .bottomTrailing : .topTrailing)
            : (state.bubbleAbove ? .bottomLeading : .topLeading)
        ZStack(alignment: alignment) {
            Color.clear
            HStack(alignment: state.bubbleAbove ? .bottom : .top, spacing: 6) {
                if state.bubbleOnLeft { bubbles; pointerArea } else { pointerArea; bubbles }
            }
            .padding(6)
        }
        .frame(width: 380, height: 260)
    }

    private var pointerArea: some View {
        CompanionPointer(state: state).frame(width: 24 * look.pointerScale, height: 24 * look.pointerScale)
    }

    private var bubbles: some View {
        VStack(alignment: state.bubbleOnLeft ? .trailing : .leading, spacing: 5) {
            if let label = state.pointLabel {
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3.5)
                    .background(companionAccent, in: Capsule())
                    .transition(.scale(scale: 0.6, anchor: state.bubbleOnLeft ? .trailing : .leading).combined(with: .opacity))
            }
            if showsStatus || showsCaption {
                // One bubble: the orb row on top (what Sidekick is doing and how long it took), the answer under it.
                VStack(alignment: .leading, spacing: 4) {
                    if showsStatus { OrbStatus(state: state) }
                    if showsCaption && state.typed {
                        StreamingText(target: state.caption, done: !state.isBusy, accent: companionAccent,
                                      size: CompanionLook.shared.textSize, windowed: true)
                            .transition(.opacity)
                    } else if showsCaption {
                        CaptionBubble(text: state.caption, spoken: state.spokenCount, mode: state.mode,
                                      previous: state.previousCaption, id: state.captionID, bare: true)
                            .transition(.opacity.combined(with: .offset(y: state.bubbleAbove ? 4 : -4)))
                    }
                }
                .padding(.vertical, showsCaption ? 9 : 5)
                .padding(.horizontal, showsCaption ? 13 : 7)
                .frame(maxWidth: 290, alignment: .leading)
                .background(look.bubble == .glass ? AnyView(BehindWindowBlur().clipShape(RoundedRectangle(cornerRadius: showsCaption ? 14 : 20, style: .continuous))) : AnyView(EmptyView()))
                .background(RoundedRectangle(cornerRadius: showsCaption ? 14 : 20, style: .continuous).fill(look.bubbleFill))
                .overlay(RoundedRectangle(cornerRadius: showsCaption ? 14 : 20, style: .continuous).stroke(.white.opacity(0.16), lineWidth: 0.8))
                .environment(\.colorScheme, .dark)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.scale(scale: 0.85, anchor: state.bubbleOnLeft ? .topTrailing : .topLeading).combined(with: .opacity))
            }
        }
        .padding(.top, state.bubbleAbove ? 0 : 10)
        .padding(.bottom, state.bubbleAbove ? 10 : 0)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: state.pointLabel)
        .animation(.easeOut(duration: 0.2), value: state.showCaption)
        .animation(.easeOut(duration: 0.2), value: showsStatus)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: showsCaption)
    }

    private var showsCaption: Bool {
        // Typed questions show nothing until the answer's first words arrive.
        if state.typed && (state.mode == .thinking || state.caption == "Thinking…") { return false }
        return !state.textOnly && state.showCaption && !state.caption.isEmpty && !(state.mode == .thinking && state.caption == "Thinking…")   // the orb row already says it
    }

    /// The orb row shows while Sidekick listens, thinks and answers, and stays with the caption after.
    private var showsStatus: Bool {
        if state.textOnly || state.typed { return false }
        switch state.mode {
        case .listening, .thinking, .speaking, .pointing, .acting: return true
        case .done, .error: return state.showCaption
        case .idle, .resting: return state.showCaption && state.workSeconds != nil
        }
    }
}

/// The pointer itself. Each state swaps the shape in place (cross-fading), like Clicky:
/// triangle (idle, speaking, pointing, acting), waveform (listening), spinner (thinking).
struct CompanionPointer: View {
    @ObservedObject var state: CompanionState
    @ObservedObject private var look = CompanionLook.shared

    /// What the pointer shows. Questions typed into the top bar are answered there, so the pointer stays idle
    /// (no spinner, no pulse) unless the answer points at something or works on the screen.
    private var mode: CompanionMode {
        guard state.textOnly else { return state.mode }
        switch state.mode {
        case .pointing, .acting, .listening: return state.mode
        default: return .idle
        }
    }

    var body: some View {
        let mode = self.mode
        ZStack {
            // Soft glow: a blurred copy behind (no SwiftUI shadow: in a transparent window it can render as a dark box).
            RoundedTriangle()
                .fill(companionAccent.opacity(mode == .speaking && state.wordPulse ? 0.75 : 0.55))
                .frame(width: 17 * look.pointerScale, height: 17 * look.pointerScale)
                .blur(radius: 4.5)
                .rotationEffect(.degrees(state.tipAngle))
                .opacity(showsTriangle ? 1 : 0)
            RoundedTriangle()
                .fill(mode == .error ? Color(red: 1, green: 0.62, blue: 0.2) : companionAccent)
                .frame(width: 13 * look.pointerScale, height: 13 * look.pointerScale)
                .rotationEffect(.degrees(state.tipAngle))
                .scaleEffect(mode == .done ? 1.25 : (mode == .speaking && state.wordPulse ? 1.12 : 1))
                .opacity(showsTriangle ? (mode == .resting ? 0.55 : 1) : 0)
                .animation(.spring(response: 0.22, dampingFraction: 0.6), value: state.wordPulse)
                .animation(.easeOut(duration: 0.2), value: mode)

            if state.hello > 0 {
                HelloRing().id(state.hello)
            }
            if mode == .listening {
                ListeningBars(level: state.level).transition(.opacity)
            }
            if mode == .thinking && !state.typed {
                PointerSpinner().transition(.opacity)
            }
            if let badge = state.badge, mode == .acting {
                Image(systemName: badge)
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(2.5)
                    .background(companionAccent, in: Circle())
                    .offset(x: 9, y: 9)
            }
        }
        .animation(.easeOut(duration: 0.15), value: mode)
    }

    private var showsTriangle: Bool { mode != .listening && (mode != .thinking || state.typed) }
}

/// A soft ring that grows out of the pointer and fades, played once when Sidekick says hello.
/// Kept small enough to stay inside the overlay window, which ends ~18 pt from the pointer.
struct HelloRing: View {
    @StateObject private var t = Local<CGFloat>(0)
    var body: some View {
        ZStack {
            Circle().stroke(companionAccent.opacity(0.55 * (1 - t.value)), lineWidth: 2)
                .frame(width: 8 + 20 * t.value, height: 8 + 20 * t.value)
            Circle().stroke(companionAccent.opacity(0.35 * (1 - t.value)), lineWidth: 1.2)
                .frame(width: 6 + 30 * t.value, height: 6 + 30 * t.value)
        }
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeOut(duration: 1.1)) { t.value = 1 } }
    }
}

struct Triangle: Shape {
    /// Equilateral triangle centered in the rect, tip up (rotation turns it toward the target).
    func path(in rect: CGRect) -> Path {
        let size = min(rect.width, rect.height)
        let h = size * sqrt(3) / 2
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.midY - h / 1.5))
        p.addLine(to: CGPoint(x: rect.midX - size / 2, y: rect.midY + h / 3))
        p.addLine(to: CGPoint(x: rect.midX + size / 2, y: rect.midY + h / 3))
        p.closeSubpath()
        return p
    }
}

/// The pointer's shape: a triangle with softly rounded corners, tip up.
struct RoundedTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) * 0.16
        let tri = Triangle().path(in: rect.insetBy(dx: r * 0.6, dy: r * 0.6))
        return tri.strokedPath(StrokeStyle(lineWidth: r * 1.2, lineJoin: .round)).union(tri)
    }
}

/// Five thin bars that react to the microphone level (Clicky's listening state).
struct ListeningBars: View {
    let level: Float
    private let profile: [CGFloat] = [0.45, 0.75, 1, 0.75, 0.45]
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 1.6) {
                ForEach(0..<5, id: \.self) { i in
                    let eased = pow(min(max(CGFloat(level) - 0.006, 0) * 3, 1), 0.75)
                    let idle = (sin(CGFloat(t) * 3.6 + CGFloat(i) * 0.35) + 1) / 2 * 1.5
                    Capsule()
                        .fill(companionAccent)
                        .frame(width: 1.8, height: 3 + eased * 10 * profile[i] + idle)
                }
            }
        }
        .frame(width: 18, height: 16)
    }
}

struct PointerSpinner: View {
    @StateObject private var spin = Local(false)
    var body: some View {
        Circle()
            .trim(from: 0.15, to: 0.85)
            .stroke(AngularGradient(colors: [companionAccent.opacity(0), companionAccent], center: .center),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 11, height: 11)
            .rotationEffect(.degrees(spin.value ? 360 : 0))
            .onAppear { withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { spin.value = true } }
    }
}

/// Dark caption like Clicky's response overlay; words already spoken are bright, the rest dimmer.
/// Live captions in the style of good subtitles: the sentence being spoken, with words lighting up as they're
/// said, and the previous sentence small and faded above it. Each new sentence slides in. Long sentences show the
/// part being spoken, so nothing is cut off and replies never pile up into one block.
struct CaptionBubble: View {
    let text: String
    let spoken: Int
    let mode: CompanionMode
    var previous: String = ""
    var id: Int = 0
    /// Inside the orb bubble: no background of its own.
    var bare = false

    var body: some View {
        if bare { lines } else {
            lines
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.08).opacity(0.94)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.white.opacity(0.16), lineWidth: 0.8))
                .environment(\.colorScheme, .dark)
        }
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !previous.isEmpty, mode == .speaking || mode == .pointing {
                Text(previous)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.38))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .transition(.opacity)
            }
            let (shown, spokenHere, leadingEllipsis) = Self.window(text, spoken: spoken)
            Self.words(shown, spoken: spokenHere, leadingEllipsis: leadingEllipsis)
                .font(.system(size: CompanionLook.shared.textSize, weight: .regular))
                .italic(mode == .listening)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .id(id)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: id)
        .animation(.easeOut(duration: 0.12), value: spoken)
    }

    /// Spoken words bright, the word being said slightly emphasized, upcoming words dim.
    static func words(_ text: String, spoken: Int, leadingEllipsis: Bool) -> Text {
        var out = Text(leadingEllipsis ? "… " : "")
        var offset = 0
        let tokens = text.split(separator: " ", omittingEmptySubsequences: false)
        for (i, token) in tokens.enumerated() {
            let word = String(token) + (i < tokens.count - 1 ? " " : "")
            let end = offset + word.count
            let piece: Text
            if end <= spoken { piece = Text(word).foregroundColor(.white) }
            else if offset < spoken { piece = Text(word).foregroundColor(.white).fontWeight(.medium) }
            else { piece = Text(word).foregroundColor(.white.opacity(0.42)) }
            out = out + piece
            offset = end
        }
        return out
    }

    /// For long sentences, the ~130-character stretch (cut at word boundaries) that contains the spoken position.
    static func window(_ text: String, spoken: Int) -> (String, Int, Bool) {
        guard text.count > 170 else { return (text, spoken, false) }
        var segments: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            if current.count + word.count + 1 > 130, !current.isEmpty { segments.append(current); current = "" }
            current += (current.isEmpty ? "" : " ") + word
        }
        if !current.isEmpty {
            if current.count < 40, let last = segments.popLast() { segments.append(last + " " + current) } else { segments.append(current) }
        }
        var start = 0
        for (i, seg) in segments.enumerated() {
            let end = start + seg.count + 1
            if spoken < end || i == segments.count - 1 { return (seg, max(spoken - start, 0), i > 0) }
            start = end
        }
        return (text, spoken, false)
    }
}

// MARK: - Drawing on screen

/// Hand-drawn circles over real screen elements (the only kind of drawing Sidekick does), plus a ripple where a
/// real click lands. Each drawing is its own small click-through panel, so nothing covers the rest of the screen.
@MainActor
final class AnnotationOverlay {
    private var active: [(panel: OverlayPanel, model: AnnotationModel)] = []
    var windows: [NSWindow] { active.map(\.panel) }
    private static let margin: CGFloat = 48

    /// Draws a circle around `rect` (AppKit space). Any shape request becomes a circle.
    func draw(_ shape: Directive.Shape, around rect: CGRect, lifetime: Double? = 6) {
        guard shape != .point else { return }
        let target = rect.insetBy(dx: -6, dy: -5)
        let frame = target.insetBy(dx: -Self.margin, dy: -Self.margin)
        let model = AnnotationModel(kind: .circle, target: CGRect(x: Self.margin, y: Self.margin, width: target.width, height: target.height),
                                    seed: Double.random(in: 0...1))
        let panel = show(model, frame: frame)
        if active.count > 4 { remove(active[0].panel) }
        if let lifetime {
            DispatchQueue.main.asyncAfter(deadline: .now() + lifetime) { [weak self, weak panel] in
                guard let self, let panel, self.active.contains(where: { $0.panel === panel }) else { return }
                self.remove(panel)
            }
        }
    }

    func ripple(at rect: CGRect) {
        let frame = rect.insetBy(dx: -40, dy: -40)
        let model = AnnotationModel(kind: .ripple, target: CGRect(x: 40, y: 40, width: rect.width, height: rect.height), seed: 0)
        let panel = show(model, frame: frame)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, weak panel] in if let panel { self?.remove(panel) } }
    }

    @discardableResult
    private func show(_ model: AnnotationModel, frame: CGRect) -> OverlayPanel {
        let panel = OverlayPanel(size: frame.size)
        panel.setFrame(frame, display: false)
        panel.contentView = NSHostingView(rootView: AnnotationView(model: model))
        panel.orderFrontRegardless()
        active.append((panel, model))
        return panel
    }

    func clear() {
        for a in active { fadeOut(a.panel) }
        active.removeAll()
    }

    private func remove(_ panel: NSWindow) {
        active.removeAll { $0.panel === panel }
        fadeOut(panel)
    }

    private func fadeOut(_ panel: NSWindow) {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; panel.animator().alphaValue = 0 }) {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                // Dropping the hosting view ends its SwiftUI animations, so hidden drawings cost nothing.
                panel.contentView = nil
            }
        }
    }
}

@MainActor
final class AnnotationModel: ObservableObject {
    enum Kind { case circle, ripple }
    let kind: Kind
    /// Target rect in the panel's SwiftUI coordinates (origin top-left).
    let target: CGRect
    let seed: Double
    @Published var progress: CGFloat = 0
    init(kind: Kind, target: CGRect, seed: Double) {
        self.kind = kind
        self.target = target
        self.seed = seed
    }
}

struct AnnotationView: View {
    @ObservedObject var model: AnnotationModel

    var body: some View {
        ZStack {
            switch model.kind {
            case .ripple:
                Circle().stroke(companionAccent, lineWidth: 2.5)
                    .frame(width: 26, height: 26)
                    .scaleEffect(0.5 + model.progress * 1.7)
                    .opacity(1 - model.progress)
                    .position(x: model.target.midX, y: model.target.midY)
            case .circle:
                let doodle = DoodleCircle(target: model.target, seed: model.seed)
                // A soft halo drawn as a wide faint stroke (no shadows: they got clipped into a box).
                doodle.trim(from: 0, to: model.progress)
                    .stroke(companionAccent.opacity(0.16), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                doodle.trim(from: 0, to: model.progress)
                    .stroke(companionAccent, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            // Animate from an empty stroke once the view is on screen, so the circle is visibly drawn.
            let animation: Animation = model.kind == .circle ? .timingCurve(0.4, 0.0, 0.2, 1, duration: 0.8) : .easeOut(duration: 0.6)
            withAnimation(animation) { model.progress = 1 }
        }
    }
}

/// A near-perfect circle with just enough hand-drawn feel: an ellipse through evenly spaced points with tiny
/// (±1%) irregularity, joined by smooth Catmull-Rom curves, finishing slightly past where it started.
struct DoodleCircle: Shape {
    let target: CGRect
    let seed: Double

    func path(in _: CGRect) -> Path {
        let cx = target.midX, cy = target.midY
        // Stay round-ish for wide targets: an ellipse, but not a flat sliver.
        let rx = target.width / 2 + 7, ry = max(target.height / 2 + 7, min(rx * 0.45, target.height / 2 + 16))
        let tilt = (seed - 0.5) * 0.04
        let start = -Double.pi * (0.62 + seed * 0.06)
        let sweep = Double.pi * 2 * 1.06
        let count = 20
        var pts: [CGPoint] = []
        for k in 0...count {
            let t = Double(k) / Double(count)
            let a = start + t * sweep
            let jitter = 1 + 0.01 * sin(Double(k) * 2.1 + seed * 9) + 0.025 * t
            let x0 = rx * CGFloat(jitter) * CGFloat(cos(a)), y0 = ry * CGFloat(jitter) * CGFloat(sin(a))
            pts.append(CGPoint(x: cx + x0 * CGFloat(cos(tilt)) - y0 * CGFloat(sin(tilt)),
                               y: cy + x0 * CGFloat(sin(tilt)) + y0 * CGFloat(cos(tilt))))
        }
        var p = Path()
        p.move(to: pts[0])
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, pts.count - 1)]
            p.addCurve(to: p2,
                       control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                       control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        return p
    }
}
