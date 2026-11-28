import SwiftUI

/// The opening of the Sidekick app: black, and the orb. It fades up, turns in one steady white animation, then
/// the app unfolds out of it in a widening circle. No text, no rings. A click skips it.
@MainActor
enum SplashOrb {
    /// A big white orb, made fresh for each opening and let go after.
    static var orb: Orb?
    static func prepare() { if orb == nil { orb = Orb(points: 64, css: 240, dpr: 2); orb?.set("weaving") } }
    static func release() { orb = nil }
}

struct StudioSplash: View {
    /// Called when the app should start unfolding (the root animates the reveal), then when the splash is gone.
    let unfold: () -> Void
    let done: () -> Void
    @StateObject private var start = Local(Date())
    @StateObject private var unfolded = Local(false)
    private let hold = 1.9

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { ctx in
            let t = ctx.date.timeIntervalSince(start.value)
            let out = ease((t - hold) / 0.5)
            ZStack {
                Color.black.opacity(1 - out)
                if let orb = SplashOrb.orb {
                    OrbRepresentable(orb: orb)
                        .frame(width: 240, height: 240)
                        .opacity(ease((t - 0.15) / 0.7) * (1 - out))
                        .scaleEffect(0.92 + 0.08 * ease((t - 0.15) / 1.0) - 0.25 * out)
                }
            }
            .onChange(of: Int(t * 10)) { _ in
                if t > hold, !unfolded.value { unfolded.value = true; unfold() }
                if t > hold + 0.6 { done() }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { start.value = Date().addingTimeInterval(-hold) }
        .allowsHitTesting(!unfolded.value)
    }

    private func ease(_ x: Double) -> Double { let c = min(max(x, 0), 1); return 1 - pow(1 - c, 3) }
}

/// The app, revealed through a circle that widens out of the orb.
struct UnfoldMask: View {
    let progress: Double
    var body: some View {
        GeometryReader { g in
            let r = max(hypot(g.size.width, g.size.height) * progress, 0.01)
            Circle()
                .frame(width: r * 2, height: r * 2)
                .position(x: g.size.width / 2, y: g.size.height / 2)
        }
    }
}
