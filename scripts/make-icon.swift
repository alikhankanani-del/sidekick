// Draws the app icon.
//   swift scripts/make-icon.swift <out.iconset> [design]      writes every size of one design (default: frost)
//   swift scripts/make-icon.swift --sheet <out.png>            a side-by-side sheet of all designs, to choose from
import AppKit

enum Design: String, CaseIterable { case shard, frost, blackice, aurora, snowflake }

let args = CommandLine.arguments
let sheet = args.count > 2 && args[1] == "--sheet"
let design = Design(rawValue: args.count > 2 && !sheet ? args[2] : "shard") ?? .shard

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map { rgb($0.0, $0.1) } as CFArray, locations: stops.map(\.2))!
}

/// The companion: a round body drawn out to a pointer tip at the upper left, in a unit square (y up).
func companionPath(in r: CGRect) -> CGMutablePath {
    let s = r.width
    let c = CGPoint(x: r.minX + s * 0.58, y: r.minY + s * 0.42), rad = s * 0.34
    let tip = CGPoint(x: r.minX + s * 0.07, y: r.minY + s * 0.93)
    let base = atan2(tip.y - c.y, tip.x - c.x)
    let p = CGMutablePath()
    p.move(to: tip)
    p.addLine(to: CGPoint(x: c.x + rad * cos(base - 0.5), y: c.y + rad * sin(base - 0.5)))
    p.addArc(center: c, radius: rad, startAngle: base - 0.5, endAngle: base + 0.5 - 2 * .pi, clockwise: true)
    p.closeSubpath()
    return p
}

func eyes(in r: CGRect) -> [CGRect] {
    let s = r.width
    return [-0.115, 0.115].map { dx in CGRect(x: r.minX + s * (0.58 + dx - 0.045), y: r.minY + s * 0.36, width: s * 0.09, height: s * 0.18) }
}

func render(_ design: Design, _ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let g = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px)
    let inset = s * 0.1
    let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let w = tile.width
    let squircle = CGPath(roundedRect: tile, cornerWidth: w * 0.225, cornerHeight: w * 0.225, transform: nil)

    // Drop shadow under the tile.
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: rgb(0x000000, 0.45))
    g.addPath(squircle); g.setFillColor(rgb(0x000000)); g.fillPath()
    g.restoreGState()

    g.saveGState()
    g.addPath(squircle); g.clip()

    switch design {
    case .shard:
        // Flat colour only: a dark slate tile and one crystal in five flat facets.
        g.setFillColor(rgb(0x0B0E13)); g.fill(tile)
        let box = CGRect(x: tile.midX - w * 0.27, y: tile.midY - w * 0.335, width: w * 0.54, height: w * 0.67)
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: box.minX + box.width * x / 80, y: box.maxY - box.height * y / 100) }
        let facets: [([CGPoint], UInt32)] = [
            ([P(40, 4), P(70, 40), P(40, 48)], 0xD6F1FF),
            ([P(40, 4), P(40, 48), P(10, 30)], 0x7FCBFF),
            ([P(10, 30), P(40, 48), P(18, 62)], 0x3B8BE6),
            ([P(40, 48), P(70, 40), P(52, 96)], 0x2463C9),
            ([P(18, 62), P(40, 48), P(52, 96)], 0x2F76DB),
        ]
        for (pts, c) in facets {
            let f = CGMutablePath(); f.addLines(between: pts); f.closeSubpath()
            g.addPath(f); g.setFillColor(rgb(c)); g.fillPath()
        }
    case .frost:
        g.drawLinearGradient(gradient([(0x0E1B33, 1, 0), (0x050A16, 1, 0.6), (0x02040A, 1, 1)]), start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
        g.drawRadialGradient(gradient([(0x5FD4FF, 0.35, 0), (0x5FD4FF, 0, 1)]), startCenter: CGPoint(x: tile.midX + w * 0.06, y: tile.midY - w * 0.02), startRadius: 0,
                             endCenter: CGPoint(x: tile.midX + w * 0.06, y: tile.midY - w * 0.02), endRadius: w * 0.55, options: [])
        // Frost specks.
        var seed: UInt64 = 7
        func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(UInt32.max >> 1) }
        for _ in 0..<140 {
            let p = CGPoint(x: tile.minX + rnd() * w, y: tile.minY + rnd() * w)
            let r = w * (0.002 + rnd() * 0.005)
            g.setFillColor(rgb(0xDFF6FF, 0.08 + rnd() * 0.25))
            g.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
        let box = tile.insetBy(dx: w * 0.17, dy: w * 0.17).offsetBy(dx: -w * 0.01, dy: 0)
        let body = companionPath(in: box)
        g.saveGState()
        g.setShadow(offset: .zero, blur: w * 0.09, color: rgb(0x48C8FF, 0.9))
        g.addPath(body); g.setFillColor(rgb(0x9FE6FF)); g.fillPath()
        g.restoreGState()
        g.saveGState()
        g.addPath(body); g.clip()
        g.drawLinearGradient(gradient([(0xFFFFFF, 1, 0), (0xC9F1FF, 1, 0.35), (0x6CCBFF, 1, 0.75), (0x2A7BFF, 1, 1)]), start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: [])
        // Ice facets.
        g.setStrokeColor(rgb(0xFFFFFF, 0.35)); g.setLineWidth(w * 0.006)
        for (a, b) in [((0.2, 0.8), (0.62, 0.45)), ((0.62, 0.45), (0.9, 0.3)), ((0.62, 0.45), (0.55, 0.1)), ((0.35, 0.65), (0.3, 0.3))] {
            g.move(to: CGPoint(x: box.minX + box.width * a.0, y: box.minY + box.width * a.1))
            g.addLine(to: CGPoint(x: box.minX + box.width * b.0, y: box.minY + box.width * b.1))
        }
        g.strokePath()
        g.restoreGState()
        g.addPath(body); g.setStrokeColor(rgb(0xFFFFFF, 0.8)); g.setLineWidth(w * 0.008); g.strokePath()
        for e in eyes(in: box) {
            g.addPath(CGPath(roundedRect: e, cornerWidth: e.width / 2, cornerHeight: e.width / 2, transform: nil))
            g.setFillColor(rgb(0x061226)); g.fillPath()
        }

    case .blackice:
        g.drawLinearGradient(gradient([(0x16191F, 1, 0), (0x07080B, 1, 1)]), start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.minY), options: [])
        // A cursor arrow cut from glacial glass, in facets.
        let o = CGPoint(x: tile.minX + w * 0.3, y: tile.minY + w * 0.82)
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + w * x, y: o.y - w * y) }
        let outline = [P(0, 0), P(0, 0.62), P(0.15, 0.48), P(0.26, 0.72), P(0.36, 0.67), P(0.25, 0.44), P(0.45, 0.44)]
        let arrow = CGMutablePath(); arrow.addLines(between: outline); arrow.closeSubpath()
        g.saveGState()
        g.setShadow(offset: .zero, blur: w * 0.1, color: rgb(0x2EC5FF, 0.85))
        g.addPath(arrow); g.setFillColor(rgb(0x2EC5FF)); g.fillPath()
        g.restoreGState()
        let facets: [([CGPoint], UInt32, UInt32)] = [
            ([P(0, 0), P(0, 0.62), P(0.15, 0.48)], 0xE8FBFF, 0x7CDBFF),
            ([P(0, 0), P(0.15, 0.48), P(0.45, 0.44)], 0x8FE3FF, 0x1E8CFF),
            ([P(0.15, 0.48), P(0.26, 0.72), P(0.36, 0.67), P(0.25, 0.44)], 0x4FB8FF, 0x0F4FD6),
        ]
        for (pts, a, b) in facets {
            let f = CGMutablePath(); f.addLines(between: pts); f.closeSubpath()
            g.saveGState(); g.addPath(f); g.clip()
            let bb = f.boundingBox
            g.drawLinearGradient(gradient([(a, 1, 0), (b, 1, 1)]), start: CGPoint(x: bb.minX, y: bb.maxY), end: CGPoint(x: bb.maxX, y: bb.minY), options: [])
            g.restoreGState()
        }
        g.addPath(arrow); g.setStrokeColor(rgb(0xFFFFFF, 0.9)); g.setLineWidth(w * 0.009); g.setLineJoin(.round); g.strokePath()
        // A thin crack of light.
        g.move(to: P(0.06, 0.12)); g.addLine(to: P(0.1, 0.3)); g.addLine(to: P(0.07, 0.42))
        g.setStrokeColor(rgb(0xFFFFFF, 0.7)); g.setLineWidth(w * 0.005); g.strokePath()

    case .aurora:
        g.drawLinearGradient(gradient([(0x0A1030, 1, 0), (0x040616, 1, 1)]), start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.minY), options: [])
        for (i, (c1, c2)) in [(0x00F0C8, 0x2D7BFF), (0x7A5CFF, 0x00D5FF), (0x00FFA3, 0x6A3DFF)].enumerated() {
            let k = CGFloat(i)
            let band = CGMutablePath()
            let y0 = tile.minY + w * (0.55 + 0.1 * k)
            band.move(to: CGPoint(x: tile.minX - w * 0.1, y: y0))
            band.addCurve(to: CGPoint(x: tile.maxX + w * 0.1, y: y0 + w * 0.05), control1: CGPoint(x: tile.minX + w * 0.3, y: y0 + w * 0.32), control2: CGPoint(x: tile.minX + w * 0.65, y: y0 - w * 0.28))
            band.addLine(to: CGPoint(x: tile.maxX + w * 0.1, y: y0 - w * 0.06))
            band.addCurve(to: CGPoint(x: tile.minX - w * 0.1, y: y0 - w * 0.1), control1: CGPoint(x: tile.minX + w * 0.6, y: y0 - w * 0.36), control2: CGPoint(x: tile.minX + w * 0.3, y: y0 + w * 0.2))
            band.closeSubpath()
            g.saveGState()
            g.setShadow(offset: .zero, blur: w * 0.08, color: rgb(UInt32(c1), 0.8))
            g.addPath(band); g.clip()
            g.drawLinearGradient(gradient([(UInt32(c1), 0.55, 0), (UInt32(c2), 0.25, 1)]), start: CGPoint(x: tile.minX, y: y0), end: CGPoint(x: tile.maxX, y: y0), options: [])
            g.restoreGState()
        }
        // A frosted orb with the companion's tip.
        let c = CGPoint(x: tile.midX + w * 0.04, y: tile.minY + w * 0.38), r = w * 0.2
        g.saveGState()
        g.setShadow(offset: .zero, blur: w * 0.08, color: rgb(0x9AF7FF, 0.8))
        let orb = companionPath(in: CGRect(x: c.x - r * 1.7, y: c.y - r * 1.23, width: r * 2.95, height: r * 2.95))
        g.addPath(orb); g.setFillColor(rgb(0xE6FDFF, 0.95)); g.fillPath()
        g.restoreGState()
        g.saveGState(); g.addPath(orb); g.clip()
        g.drawRadialGradient(gradient([(0xFFFFFF, 1, 0), (0xBDF4FF, 1, 0.5), (0x4FA8FF, 1, 1)]), startCenter: CGPoint(x: c.x - r * 0.3, y: c.y + r * 0.4), startRadius: 0, endCenter: c, endRadius: r * 1.4, options: [])
        g.restoreGState()

    case .snowflake:
        g.drawLinearGradient(gradient([(0x1A1E26, 1, 0), (0x0A0C10, 1, 1)]), start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
        g.drawRadialGradient(gradient([(0x39C6FF, 0.28, 0), (0x39C6FF, 0, 1)]), startCenter: CGPoint(x: tile.midX, y: tile.midY), startRadius: 0, endCenter: CGPoint(x: tile.midX, y: tile.midY), endRadius: w * 0.5, options: [])
        let c = CGPoint(x: tile.midX, y: tile.midY)
        let arm = w * 0.32
        let flake = CGMutablePath()
        for i in 0..<6 {
            let a = CGFloat(i) * .pi / 3 + .pi / 2
            let end = CGPoint(x: c.x + arm * cos(a), y: c.y + arm * sin(a))
            flake.move(to: c); flake.addLine(to: end)
            for t in [0.45, 0.72] as [CGFloat] {
                let m = CGPoint(x: c.x + arm * t * cos(a), y: c.y + arm * t * sin(a))
                let b = arm * (0.36 - t * 0.22)
                for d in [-1.0, 1.0] as [CGFloat] {
                    flake.move(to: m)
                    flake.addLine(to: CGPoint(x: m.x + b * cos(a + d * .pi / 4), y: m.y + b * sin(a + d * .pi / 4)))
                }
            }
        }
        g.saveGState()
        g.setShadow(offset: .zero, blur: w * 0.07, color: rgb(0x52D3FF, 1))
        g.addPath(flake); g.setStrokeColor(rgb(0xE9FBFF)); g.setLineWidth(w * 0.03); g.setLineCap(.round); g.strokePath()
        g.restoreGState()
        // The top arm ends in a cursor tip.
        let tipC = CGPoint(x: c.x, y: c.y + arm + w * 0.02)
        let tip = CGMutablePath()
        tip.addLines(between: [CGPoint(x: tipC.x, y: tipC.y + w * 0.08), CGPoint(x: tipC.x - w * 0.07, y: tipC.y - w * 0.04), CGPoint(x: tipC.x + w * 0.07, y: tipC.y - w * 0.04)])
        tip.closeSubpath()
        g.saveGState(); g.setShadow(offset: .zero, blur: w * 0.05, color: rgb(0x52D3FF, 1))
        g.addPath(tip); g.setFillColor(rgb(0xFFFFFF)); g.fillPath(); g.restoreGState()
        g.setFillColor(rgb(0x0A0C10)); g.fillEllipse(in: CGRect(x: c.x - w * 0.045, y: c.y - w * 0.045, width: w * 0.09, height: w * 0.09))
        g.setFillColor(rgb(0x7FE0FF)); g.fillEllipse(in: CGRect(x: c.x - w * 0.025, y: c.y - w * 0.025, width: w * 0.05, height: w * 0.05))
    }

    g.restoreGState()
    if design == .shard {
        g.addPath(squircle); g.setStrokeColor(rgb(0xFFFFFF, 0.08)); g.setLineWidth(max(1, s * 0.003)); g.strokePath()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
    // Glass rim: a bright top edge fading down.
    g.saveGState()
    g.addPath(squircle); g.clip()
    g.drawLinearGradient(gradient([(0xFFFFFF, 0.14, 0), (0xFFFFFF, 0, 0.35)]), start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.minY), options: [])
    g.restoreGState()
    g.addPath(squircle); g.setStrokeColor(rgb(0xBFEAFF, 0.22)); g.setLineWidth(max(1, s * 0.004)); g.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

if sheet {
    let cell = 512, pad = 40
    let names = ["Shard", "Frost", "Black Ice", "Aurora", "Snowflake"]
    let width = Design.allCases.count * (cell + pad) + pad, height = cell + 2 * pad + 50
    let out = NSImage(size: NSSize(width: width, height: height))
    out.lockFocus()
    NSColor(srgbRed: 0.04, green: 0.045, blue: 0.06, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    for (i, d) in Design.allCases.enumerated() {
        let img = NSImage(size: NSSize(width: cell, height: cell)); img.addRepresentation(render(d, cell))
        let x = pad + i * (cell + pad)
        img.draw(in: NSRect(x: x, y: pad + 50, width: cell, height: cell))
        let label = NSAttributedString(string: "\(i + 1)  \(names[i])", attributes: [.font: NSFont.systemFont(ofSize: 26, weight: .semibold), .foregroundColor: NSColor.white])
        label.draw(at: NSPoint(x: x + cell / 2 - Int(label.size().width) / 2, y: pad))
    }
    out.unlockFocus()
    let rep = NSBitmapImageRep(data: out.tiffRepresentation!)!
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
} else {
    let out = URL(fileURLWithPath: args[1])
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        try render(design, base).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
        try render(design, base * 2).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
}
