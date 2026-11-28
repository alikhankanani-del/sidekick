import AppKit

/// Sidekick's mark: one crystal shard, its facet lines cut out (the app icon, as a template image).
enum SidekickGlyph {
    static func image(_ size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let s = size / 18
            // The shard drawn in an 80 x 100 box, scaled into the middle of the square.
            func P(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: (9 - 6.8 + x * 0.17) * s, y: (17.3 - y * 0.166) * s) }
            let outline = NSBezierPath()
            outline.move(to: P(40, 4))
            for p in [P(70, 40), P(52, 96), P(18, 62), P(10, 30)] { outline.line(to: p) }
            outline.close()
            NSColor.black.setFill()
            outline.fill()
            let facets = NSBezierPath()
            for (a, b) in [(P(40, 4), P(40, 48)), (P(10, 30), P(40, 48)), (P(70, 40), P(40, 48)), (P(18, 62), P(40, 48)), (P(40, 48), P(52, 96))] {
                facets.move(to: a); facets.line(to: b)
            }
            facets.lineWidth = 0.9 * s
            facets.lineCapStyle = .round
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            facets.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}
