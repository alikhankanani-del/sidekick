import AppKit

/// Autopilot: which actions an agent may take without asking. Everyday navigation (opening apps and sites,
/// clicking around, scrolling, typing a search) just happens. Anything that sends, buys, deletes, signs in,
/// changes settings or files, or runs commands still asks, whatever the model or a web page says.
public enum ActionGuard {
    /// Words on a button that mean "this can't easily be undone or reaches other people".
    static let consequentialWords = [
        "send", "post", "publish", "tweet", "reply all", "buy", "purchase", "pay", "order", "checkout", "check out",
        "subscribe", "donate", "transfer", "delete", "remove", "trash", "erase", "discard", "empty", "uninstall",
        "install", "submit", "confirm", "agree", "accept", "allow", "authorize", "approve", "sign out", "log out",
        "sign in", "log in", "unsubscribe", "cancel subscription", "share", "invite", "upload", "book", "reserve",
        "save password", "reset", "format", "permanently",
    ]

    /// Apps where even ordinary clicks and typing can change something important.
    static let sensitiveApps: Set<String> = [
        "com.apple.systempreferences", "com.apple.Settings", "com.apple.keychainaccess", "com.apple.Terminal",
        "com.googlecode.iterm2", "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "com.apple.ScriptEditor2", "com.apple.DiskUtility", "com.apple.ActivityMonitor",
    ]

    /// Messaging and mail apps: pressing Return there usually sends something.
    static let messagingApps: Set<String> = [
        "com.apple.MobileSMS", "com.apple.mail", "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "com.hnc.Discord",
        "ru.keepcoder.Telegram", "com.microsoft.teams2", "com.microsoft.Outlook", "us.zoom.xos", "com.facebook.archon",
    ]

    /// Tools that are never automatic, even on autopilot.
    static let alwaysAsk: Set<String> = [
        "run_command", "write_text_file", "move_item", "move_to_trash", "create_folder", "quit_app",
    ]

    public struct Decision: Equatable, Sendable {
        public var ask: Bool
        public var reason: String
    }

    /// `targetLabel` is what a click would land on (from Accessibility), `frontApp` the bundle id in front.
    public static func decide(tool: String, args: ToolArgs, summary: String, risk: RiskLevel,
                              targetLabel: String?, frontApp: String?) -> Decision {
        if risk == .read { return Decision(ask: false, reason: "") }
        if alwaysAsk.contains(tool) { return Decision(ask: true, reason: "Changing files, quitting apps and commands always ask first.") }
        if risk == .low { return Decision(ask: false, reason: "") }   // open an app or a safe link, scroll, wait
        if let app = frontApp, sensitiveApps.contains(app) {
            return Decision(ask: true, reason: "This is in a sensitive app (settings, passwords or a terminal), so Sidekick asks.")
        }
        let words = (summary + " " + (targetLabel ?? "")).lowercased()
        if let w = consequentialWords.first(where: { containsWord(words, $0) }) {
            return Decision(ask: true, reason: "This looks like it could \(w) something, so Sidekick asks first.")
        }
        switch tool {
        case "type_text":
            let text = args.optionalString("text") ?? ""
            if looksSensitive(text) { return Decision(ask: true, reason: "That text looks like a password, card or account number.") }
            if text.count > 160 { return Decision(ask: true, reason: "That's a long piece of writing, so Sidekick checks with you first.") }
            if let app = frontApp, messagingApps.contains(app) { return Decision(ask: true, reason: "Typing in a messaging app asks first.") }
            return Decision(ask: false, reason: "")
        case "press_keys":
            let keys = (args.optionalString("keys") ?? summary).lowercased()
            let destructive = ["cmd+delete", "cmd+backspace", "cmd+q", "cmd+shift+delete", "cmd+option+esc", "ctrl+cmd+q"]
            if destructive.contains(where: { keys.contains($0) }) { return Decision(ask: true, reason: "That shortcut can delete, quit or lock.") }
            if keys.contains("return") || keys.contains("enter") {
                if let app = frontApp, messagingApps.contains(app) { return Decision(ask: true, reason: "Pressing Return here could send a message.") }
            }
            return Decision(ask: false, reason: "")
        case "click", "press_element":
            return Decision(ask: false, reason: "")
        default:
            return Decision(ask: true, reason: "This action can change things on your Mac.")
        }
    }

    /// Passwords, card numbers, one-time codes, IBANs: long digit runs or password-like strings.
    static func looksSensitive(_ text: String) -> Bool {
        let digits = text.filter(\.isNumber).count
        let compact = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        if compact.count >= 12, compact.allSatisfy(\.isNumber) { return true }          // card, account
        if digits >= 6, compact.count <= 8, compact.allSatisfy(\.isNumber) { return true } // one-time code
        // Password-like: one "word" mixing letters, digits and symbols.
        if !text.contains(" "), text.count >= 8, text.contains(where: \.isNumber), text.contains(where: \.isLetter),
           text.contains(where: { "!@#$%^&*_+=?~".contains($0) }), !text.contains(".") || text.contains("!") {
            return true
        }
        return false
    }

    static func containsWord(_ haystack: String, _ word: String) -> Bool {
        let pattern = "(^|[^a-z])" + NSRegularExpression.escapedPattern(for: word) + "($|[^a-z])"
        return haystack.range(of: pattern, options: .regularExpression) != nil
    }

    /// The Accessibility label of whatever is at a screen point (for deciding about a click).
    public static func label(at p: CGPoint) -> String? {
        FocusedText.elementUnderMouse(p)
    }
}
