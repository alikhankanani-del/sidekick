import AppKit
import ImageIO
import SidekickCore
import UniformTypeIdentifiers

/// Troubleshooting only (Settings › Companion, off by default): saves what Sidekick saw on each turn, with a red
/// cross where the model aimed and a green box where the pointer went, to ~/Library/Application Support/Sidekick/debug.
/// Stays on this Mac; only the newest 30 images are kept.
enum DebugSnapshots {
    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Sidekick/debug", isDirectory: true)

    static func save(jpegs: [Data], context: ScreenContext, reply: String, targets: [(CGRect, String)]) {
        guard !jpegs.isEmpty else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let aims = rawAims(reply)
        for (i, data) in jpegs.enumerated() {
            guard i < context.screens.count,
                  let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
                  let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            let screen = context.screens[i]
            let w = CGFloat(image.width), h = CGFloat(image.height)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let sx = w / screen.bounds.width, sy = h / screen.bounds.height
            // Green: where the pointer/circle actually went (global points → image pixels, origin bottom-left).
            ctx.setStrokeColor(CGColor(red: 0, green: 0.85, blue: 0.3, alpha: 1))
            ctx.setLineWidth(2)
            for (r, _) in targets where screen.bounds.intersects(r) {
                ctx.stroke(CGRect(x: (r.minX - screen.bounds.minX) * sx, y: h - (r.maxY - screen.bounds.minY) * sy,
                                  width: r.width * sx, height: r.height * sy))
            }
            // Red: the model's raw aim in normalized coordinates on this screen.
            ctx.setStrokeColor(CGColor(red: 1, green: 0.1, blue: 0.1, alpha: 1))
            for a in aims where a.screen == screen.number {
                let x = CGFloat(a.x / 1000) * w, y = h - CGFloat(a.y / 1000) * h
                ctx.move(to: CGPoint(x: x - 9, y: y)); ctx.addLine(to: CGPoint(x: x + 9, y: y))
                ctx.move(to: CGPoint(x: x, y: y - 9)); ctx.addLine(to: CGPoint(x: x, y: y + 9))
                ctx.strokePath()
            }
            guard let out = ctx.makeImage() else { continue }
            let url = directory.appendingPathComponent("\(stamp)-screen\(screen.number).jpg")
            if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
                CGImageDestinationFinalize(dest)
            }
        }
        try? (reply + "\n").write(to: directory.appendingPathComponent("\(stamp)-reply.txt"), atomically: true, encoding: .utf8)
        prune()
    }

    /// "[CIRCLE:79,655:Remote Control:screen2]" → (y 79, x 655, screen 2)
    static func rawAims(_ reply: String) -> [(y: Double, x: Double, screen: Int)] {
        guard let re = try? NSRegularExpression(pattern: #"\[\s*(?:POINT|CIRCLE|ARROW|UNDERLINE|BOX)\s*:\s*(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)([^\]]*)\]"#, options: .caseInsensitive) else { return [] }
        let ns = reply as NSString
        return re.matches(in: reply, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let y = Double(ns.substring(with: m.range(at: 1))), let x = Double(ns.substring(with: m.range(at: 2))) else { return nil }
            let rest = ns.substring(with: m.range(at: 3)).lowercased()
            let screen = rest.range(of: #"screen\s*(\d+)"#, options: .regularExpression).flatMap { Int(rest[$0].filter(\.isNumber)) } ?? 1
            return (y, x, screen)
        }
    }

    private static func prune() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        let sorted = files.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for f in sorted.dropFirst(45) { try? FileManager.default.removeItem(at: f) }
    }
}
