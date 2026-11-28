import Foundation

/// The app's display name from Info.plist.
enum AppBrand {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Sidekick"
}
