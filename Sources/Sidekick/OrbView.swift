import SwiftUI
import WebKit

/// Atticus's animated dot-sphere (the thinking-orbs engine) drawn in a small transparent web view. Each orb's
/// view is kept alive, so it never reloads between turns; `set(_:)` switches its animation.
@MainActor
final class Orb: NSObject, WKNavigationDelegate {
    /// The orb in the bubble beside the cursor.
    static let cursor = Orb()
    /// The orb in the top-right hub.
    static let hub = Orb()
    /// The orb beside a typed answer in the notch.
    static let notch = Orb()
    let view: WKWebView
    private var current = "breathing"
    private var boost = 1.0
    private var loaded = false

    /// - points: the engine's preset size (20, 32 or 64; bigger means more dots); css: how large it's drawn, in
    ///   points; tint: an "r,g,b" colour for the dots, or nil for white.
    init(points: Int = 32, css: Int = 32, dpr: Int = 3, tint: String? = nil) {
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: css, height: css))
        super.init()
        view.navigationDelegate = self
        view.setValue(false, forKey: "drawsBackground")
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><style>html,body{margin:0;background:transparent;overflow:hidden}
        canvas{width:100vw;height:100vh;display:block}</style></head><body><canvas id="o"></canvas>
        <script>\(OrbEngine.js)</script>
        <script>
        const E = window.ORB, cv = document.getElementById('o'), ctx = cv.getContext('2d'), S = \(points), C = \(css), dpr = \(dpr);
        const tint = \(tint.map { "{r:\($0.split(separator: ",")[0]),g:\($0.split(separator: ",")[1]),b:\($0.split(separator: ",")[2])}" } ?? "null");
        cv.width = cv.height = C * dpr;
        let preset = E.r('breathing', S), state = 'breathing', boost = 1, t = 0, prev = performance.now();
        window.setOrb = (s, b) => { if (s !== state) { state = s; preset = E.r(s, S); } boost = b || 1; };
        (function frame(now) {
          t += Math.min(0.05, (now - prev) / 1000) * preset.speed * boost;
          prev = now;
          const k = C * dpr / S;
          ctx.setTransform(k, 0, 0, k, 0, 0); ctx.clearRect(0, 0, S, S);
          E.p(ctx, E.M[preset.mode](S, t, preset.opts), true, tint);
          requestAnimationFrame(frame);
        })(prev);
        </script></body></html>
        """
        view.loadHTMLString(html, baseURL: nil)
    }

    /// thinking-orbs states: listening (wave), solving (cube), searching (globe), composing (ribbon), breathing (ring)…
    func set(_ state: String, boost: Double = 1) {
        if state == current && boost == self.boost { return }
        current = state
        self.boost = boost
        if loaded { apply() }
    }

    private func apply() { view.evaluateJavaScript("window.setOrb && setOrb('\(current)', \(boost))") }

    /// A state set before the page finished loading is applied once it has.
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { loaded = true; apply() }
    }
}

struct OrbRepresentable: NSViewRepresentable {
    var orb = Orb.cursor
    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        let web = orb.view
        web.removeFromSuperview()
        web.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(web)
        NSLayoutConstraint.activate([web.leadingAnchor.constraint(equalTo: host.leadingAnchor), web.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                                     web.topAnchor.constraint(equalTo: host.topAnchor), web.bottomAnchor.constraint(equalTo: host.bottomAnchor)])
        return host
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// The Atticus-style status row: the orb, what Sidekick is doing, and a live stopwatch that freezes on the
/// time it took to answer ("1.84 s").
struct OrbStatus: View {
    @ObservedObject var state: CompanionState

    var body: some View {
        HStack(spacing: 8) {
            OrbRepresentable().frame(width: 30, height: 30)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.82))
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: state.workStart == nil)) { ctx in
                if let secs = state.workStart.map({ ctx.date.timeIntervalSince($0) }) ?? state.workSeconds {
                    Text(Self.format(secs))
                        .font(.system(size: 11, weight: .regular).monospacedDigit())
                        .foregroundColor(.white.opacity(0.5))
                }
            }
        }
        .padding(.trailing, 4)
        .onAppear { sync() }
        .onChange(of: state.mode) { _ in sync() }
        .onChange(of: state.level) { _ in if state.mode == .listening { Orb.cursor.set("listening", boost: 0.6 + Double(min(state.level * 20, 1)) * 2) } }
    }

    private var label: String {
        switch state.mode {
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .speaking, .pointing: return "Answering"
        case .acting: return "Working"
        case .error: return "Couldn’t finish"
        default: return state.workSeconds == nil ? "Ready" : "Done"
        }
    }

    private func sync() {
        switch state.mode {
        case .listening: Orb.cursor.set("listening")
        case .thinking: Orb.cursor.set("solving")
        case .speaking, .pointing: Orb.cursor.set("composing")
        case .acting: Orb.cursor.set("working")
        default: Orb.cursor.set("breathing")
        }
    }

    /// Atticus's stopwatch: "0.00 s", and past a minute "4:01.27".
    static func format(_ t: Double) -> String {
        t < 60 ? String(format: "%.2f s", t) : String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }
}
