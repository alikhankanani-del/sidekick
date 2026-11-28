import AppKit
import CoreText
import SwiftUI

/// Sidekick's two typefaces: Archivo for everything you read, IBM Plex Mono for labels, numbers and keys.
/// Both ship inside the app (Resources/Fonts, SIL Open Font License) and are registered at launch.
enum AppFont {
    static func registerBundled() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Archivo at a size and weight.
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .custom("Archivo", size: size).weight(weight) }
    /// IBM Plex Mono at a size and weight.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .custom("IBM Plex Mono", size: size).weight(weight) }
}
