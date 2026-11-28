import AppKit
import SidekickCore

/// Atticus-style instant commands: "open Spotify", "go to YouTube" run straight away with no AI at all.
enum InstantCommands {
    static let sites: [String: String] = [
        "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com", "google": "https://www.google.com",
        "google docs": "https://docs.google.com", "google drive": "https://drive.google.com", "google calendar": "https://calendar.google.com",
        "google maps": "https://maps.google.com", "netflix": "https://www.netflix.com", "github": "https://github.com",
        "reddit": "https://www.reddit.com", "twitter": "https://x.com", "x": "https://x.com", "instagram": "https://www.instagram.com",
        "facebook": "https://www.facebook.com", "linkedin": "https://www.linkedin.com", "amazon": "https://www.amazon.com",
        "wikipedia": "https://www.wikipedia.org", "chatgpt": "https://chatgpt.com", "claude": "https://claude.ai",
        "whatsapp web": "https://web.whatsapp.com", "outlook": "https://outlook.live.com", "twitch": "https://www.twitch.tv",
        "pinterest": "https://www.pinterest.com", "tiktok": "https://www.tiktok.com", "canva": "https://www.canva.com",
    ]
    static let names: [String: String] = ["youtube": "YouTube", "gmail": "Gmail", "github": "GitHub", "chatgpt": "ChatGPT",
                                          "linkedin": "LinkedIn", "tiktok": "TikTok", "x": "X", "whatsapp web": "WhatsApp Web"]

    /// "note buy milk" goes to today's Obsidian note, "remember that I'm vegetarian" to Sidekick's memory, no AI.
    @MainActor static func vault(_ text: String) -> (label: String, run: () -> Void)? {
        guard ObsidianVault.shared.enabled else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let lower = t.lowercased()
        for lead in ["remember that ", "remember "] where lower.hasPrefix(lead) && t.count > lead.count + 3 {
            let fact = String(t.dropFirst(lead.count))
            return ("Remembered", { MemoryStore().remember(fact); ObsidianVault.shared.syncMemory() })
        }
        for lead in ["note that ", "note ", "jot down ", "write down ", "add a note ", "add to my notes "] where lower.hasPrefix(lead) && t.count > lead.count + 2 {
            let line = String(t.dropFirst(lead.count))
            return ("Saved to today's note", { ObsidianVault.shared.capture(line) })
        }
        return nil
    }

    /// What to open for this request, if it's a plain "open X"; nil sends it on to the AI.
    static func match(_ text: String) -> (label: String, open: () -> Void)? {
        var t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        for lead in ["hey sidekick ", "sidekick ", "please ", "can you ", "could you "] where t.hasPrefix(lead) { t = String(t.dropFirst(lead.count)) }
        guard let verb = ["open up ", "open ", "launch ", "start ", "go to ", "pull up "].first(where: { t.hasPrefix($0) }) else { return nil }
        var target = String(t.dropFirst(verb.count))
        for tail in [" for me", " please", " app", " website", " in chrome", " in safari"] where target.hasSuffix(tail) { target = String(target.dropLast(tail.count)) }
        if target.hasPrefix("the ") { target = String(target.dropFirst(4)) }
        guard !target.isEmpty, target.split(separator: " ").count <= 3 else { return nil }
        if let app = appURL(named: target) {
            let name = app.deletingPathExtension().lastPathComponent
            return ("Opening \(name)", { NSWorkspace.shared.openApplication(at: app, configuration: .init()) })
        }
        if let site = sites[target], let url = URL(string: site) {
            return ("Opening \(names[target] ?? target.capitalized)", { NSWorkspace.shared.open(url) })
        }
        if target.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)*\.(com|org|net|io|ai|dev|edu|gov|co|app|tv|me)(/\S*)?$"#, options: .regularExpression) != nil,
           let url = URL(string: "https://" + target) {
            return ("Opening \(target)", { NSWorkspace.shared.open(url) })
        }
        return nil
    }

    /// An installed app whose name matches ("chrome" finds Google Chrome).
    static func appURL(named name: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "\(home)/Applications"]
        let apps = dirs.flatMap { d in ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []).filter { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: d).appendingPathComponent($0) } }
        let key = name.lowercased()
        func base(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent.lowercased() }
        return apps.first { base($0) == key }
            ?? apps.first { base($0).split(separator: " ").contains { $0 == Substring(key) } && key.count >= 4 }
    }
}
