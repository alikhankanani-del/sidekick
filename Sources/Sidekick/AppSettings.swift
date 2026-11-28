import AppKit
import SidekickCore
import Carbon.HIToolbox
import SwiftUI

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon modifier mask (cmdKey, optionKey, …).
    var modifiers: UInt32

    static let defaultSummon = Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
    /// ⌘Esc: silences and stops everything Sidekick is doing.
    static let defaultStop = Shortcut(keyCode: UInt32(kVK_Escape), modifiers: UInt32(cmdKey))
    static let oldDefaultStop = Shortcut(keyCode: UInt32(kVK_ANSI_Period), modifiers: UInt32(controlKey | optionKey | cmdKey))
    static let defaultTools = Shortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(optionKey | cmdKey))

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(event: NSEvent) {
        keyCode = UInt32(event.keyCode)
        var m: UInt32 = 0
        let f = event.modifierFlags
        if f.contains(.command) { m |= UInt32(cmdKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        modifiers = m
    }

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    static func keyName(_ code: UInt32) -> String {
        let special: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Escape: "⎋", kVK_Tab: "⇥", kVK_Delete: "⌫",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        if let s = special[Int(code)] { return s }
        // Ask the current keyboard layout what character the key produces.
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "#\(code)" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            UCKeyTranslate(raw.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self), UInt16(code),
                           UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                           &deadKeys, chars.count, &length, &chars)
        }
        return status == noErr && length > 0 ? String(utf16CodeUnits: chars, count: length).uppercased() : "#\(code)"
    }
}

enum Theme: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var colorScheme: ColorScheme? { self == .light ? .light : (self == .dark ? .dark : nil) }
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum Brain: String, CaseIterable, Identifiable {
    case claude, chatgpt, gemini, local
    var id: String { rawValue }
    var label: String {
        switch self {
        case .claude: return "Claude (your Claude plan, via Claude Code)"
        case .chatgpt: return "ChatGPT (your ChatGPT plan, via Codex)"
        case .gemini: return "Cloud (free tiers) + local backup"
        case .local: return "Local model only"
        }
    }
}

enum DictationEngine: String, CaseIterable, Identifiable {
    case groq, apple
    var id: String { rawValue }
    var label: String { self == .groq ? "Whisper on Groq (free tier)" : "Apple on-device" }
}

enum KeepLoaded: String, CaseIterable, Identifiable {
    case afterTask, oneMinute, fiveMinutes, thirtyMinutes
    var id: String { rawValue }
    var label: String {
        switch self {
        case .afterTask: return "Unload after each task"
        case .oneMinute: return "1 minute"
        case .fiveMinutes: return "5 minutes"
        case .thirtyMinutes: return "30 minutes"
        }
    }
    /// Ollama keep_alive while a task runs.
    var ollamaValue: String {
        switch self {
        case .afterTask, .fiveMinutes: return "5m"
        case .oneMinute: return "1m"
        case .thirtyMinutes: return "30m"
        }
    }
}

/// Preferences, persisted in UserDefaults.
@MainActor
final class AppSettings: ObservableObject {
    private let d = UserDefaults.standard

    @Published var model: String { didSet { d.set(model, forKey: "model") } }
    @Published var think: Bool { didSet { d.set(think, forKey: "think") } }
    @Published var keepLoaded: KeepLoaded { didSet { d.set(keepLoaded.rawValue, forKey: "keepLoaded") } }
    @Published var askForLowRisk: Bool { didSet { d.set(askForLowRisk, forKey: "askForLowRisk") } }
    @Published var maxSteps: Int { didSet { d.set(maxSteps, forKey: "maxSteps") } }
    @Published var approvedFolders: [String] { didSet { d.set(approvedFolders, forKey: "approvedFolders") } }
    @Published var theme: Theme { didSet { d.set(theme.rawValue, forKey: "theme") } }
    @Published var voiceAutoSend: Bool { didSet { d.set(voiceAutoSend, forKey: "voiceAutoSend") } }
    @Published var summonShortcut: Shortcut { didSet { save(summonShortcut, "summonShortcut") } }
    @Published var stopShortcut: Shortcut { didSet { save(stopShortcut, "stopShortcut") } }
    /// Opens the quick-tools drawer (double-tap Option works too).
    @Published var toolsShortcut: Shortcut { didSet { save(toolsShortcut, "toolsShortcut") } }
    /// Companion: the cursor buddy stays visible (otherwise it appears only during an interaction).
    @Published var showCompanion: Bool { didSet { d.set(showCompanion, forKey: "showCompanion") } }
    @Published var voiceReplies: Bool { didSet { d.set(voiceReplies, forKey: "voiceReplies") } }
    @Published var voiceIdentifier: String? { didSet { d.set(voiceIdentifier, forKey: "voiceIdentifier") } }
    @Published var speechRate: Float { didSet { d.set(speechRate, forKey: "speechRate") } }
    /// Hold ⌃⌥ to talk (needs Input Monitoring). Holding the summon shortcut always works.
    @Published var modifierPushToTalk: Bool { didSet { d.set(modifierPushToTalk, forKey: "modifierPushToTalk") } }
    /// Which keys to hold for hold-to-talk.
    @Published var holdKeys: HoldKeys { didSet { d.set(holdKeys.rawValue, forKey: "holdKeys") } }
    /// Say a short hello when Sidekick starts.
    @Published var greetOnLaunch: Bool { didSet { d.set(greetOnLaunch, forKey: "greetOnLaunch") } }
    /// Spoken requests like "open Safari" run real (approved) actions instead of only pointing.
    @Published var companionActions: Bool { didSet { d.set(companionActions, forKey: "companionActions") } }
    /// Which model answers: Gemini (free tier, sees screenshots, falls back to local) or the local model only.
    @Published var brain: Brain { didSet { d.set(brain.rawValue, forKey: "brain") } }
    @Published var geminiModel: String { didSet { d.set(geminiModel, forKey: "geminiModel") } }
    /// The ChatGPT brain's model; empty uses the signed-in plan's default.
    @Published var chatgptModel: String { didSet { d.set(chatgptModel, forKey: "chatgptModel") } }
    /// Answer with Groq first (fastest, uses the Groq key), with Gemini taking turns Groq can't.
    @Published var groqFirst: Bool { didSet { d.set(groqFirst, forKey: "groqFirst") } }
    /// The free OpenRouter model to use (must end in ":free" so it never costs anything).
    @Published var openRouterModel: String { didSet { d.set(openRouterModel, forKey: "openRouterModel") } }
    /// Agents do everyday steps without asking; anything consequential still asks (see ActionGuard).
    @Published var autopilot: Bool { didSet { d.set(autopilot, forKey: "autopilot") } }
    /// Hand small writing jobs to Claude Code (Haiku), using the user's own Claude plan.
    @Published var claudeBridge: Bool { didSet { d.set(claudeBridge, forKey: "claudeBridge") } }
    /// Skip the screenshot when a question isn't about the screen (smaller, faster requests).
    @Published var smartScreenshots: Bool { didSet { d.set(smartScreenshots, forKey: "smartScreenshots") } }
    /// Send a screenshot with each talk-key press (Clicky-style vision). Off = element list only.
    @Published var sendScreenshots: Bool { didSet { d.set(sendScreenshots, forKey: "sendScreenshots") } }
    @Published var dictation: DictationEngine { didSet { d.set(dictation.rawValue, forKey: "dictation") } }
    /// Names and words Sidekick should spell right (hints for Whisper and Apple dictation).
    @Published var vocabulary: [String] { didSet { d.set(vocabulary, forKey: "vocabulary") } }
    /// Kokoro neural voice (falls back to the Apple voice below if unavailable).
    @Published var useKokoro: Bool { didSet { d.set(useKokoro, forKey: "useKokoro") } }
    @Published var kokoroVoice: String { didSet { d.set(kokoroVoice, forKey: "kokoroVoice") } }
    @Published var kokoroSpeed: Float { didSet { d.set(kokoroSpeed, forKey: "kokoroSpeed") } }
    /// After a reply, keep listening a few seconds for a follow-up without pressing the key again.
    @Published var followUpListening: Bool { didSet { d.set(followUpListening, forKey: "followUpListening") } }
    /// Apple's microphone noise suppression (off by default: some mics change format with it on).
    @Published var micNoiseReduction: Bool { didSet { d.set(micNoiseReduction, forKey: "micNoiseReduction") } }
    /// Troubleshooting: save what Sidekick saw each turn, with where it aimed and pointed (local only, off by default).
    @Published var saveDebugSnapshots: Bool { didSet { d.set(saveDebugSnapshots, forKey: "saveDebugSnapshots") } }

    static let defaultModel = "qwen3:4b-instruct"

    init() {
        model = d.string(forKey: "model") ?? Self.defaultModel
        think = d.bool(forKey: "think")
        keepLoaded = KeepLoaded(rawValue: d.string(forKey: "keepLoaded") ?? "") ?? .fiveMinutes
        askForLowRisk = d.bool(forKey: "askForLowRisk")
        maxSteps = d.object(forKey: "maxSteps") as? Int ?? 15
        approvedFolders = d.stringArray(forKey: "approvedFolders") ?? []
        theme = Theme(rawValue: d.string(forKey: "theme") ?? "") ?? .system
        voiceAutoSend = d.object(forKey: "voiceAutoSend") as? Bool ?? true
        summonShortcut = Self.load("summonShortcut") ?? .defaultSummon
        // The old default (⌃⌥⌘.) moves to the new one; a shortcut the user picked themselves stays.
        stopShortcut = Self.load("stopShortcut").flatMap { $0 == .oldDefaultStop ? nil : $0 } ?? .defaultStop
        toolsShortcut = Self.load("toolsShortcut") ?? .defaultTools
        showCompanion = d.object(forKey: "showCompanion") as? Bool ?? true
        voiceReplies = d.object(forKey: "voiceReplies") as? Bool ?? true
        voiceIdentifier = d.string(forKey: "voiceIdentifier")
        speechRate = d.object(forKey: "speechRate") as? Float ?? 0.52
        modifierPushToTalk = d.object(forKey: "modifierPushToTalk") as? Bool ?? true
        holdKeys = HoldKeys(rawValue: d.string(forKey: "holdKeys") ?? "") ?? .controlOption
        greetOnLaunch = d.object(forKey: "greetOnLaunch") as? Bool ?? true
        companionActions = d.object(forKey: "companionActions") as? Bool ?? true
        // Nothing chosen yet (a fresh Mac): start on whichever plan's tool is installed here.
        brain = Brain(rawValue: d.string(forKey: "brain") ?? "")
            ?? (ClaudeTalkBrain.executable != nil ? .claude : Codex.executable != nil ? .chatgpt : .gemini)
        geminiModel = d.string(forKey: "geminiModel") ?? "gemini-3.8-flash"
        chatgptModel = d.string(forKey: "chatgptModel") ?? ""
        groqFirst = d.object(forKey: "groqFirst") as? Bool ?? true
        openRouterModel = d.string(forKey: "openRouterModel") ?? "google/gemma-4-26b-a4b-it:free"
        autopilot = d.object(forKey: "autopilot") as? Bool ?? true
        claudeBridge = d.bool(forKey: "claudeBridge")
        smartScreenshots = d.object(forKey: "smartScreenshots") as? Bool ?? true
        sendScreenshots = d.object(forKey: "sendScreenshots") as? Bool ?? true
        // Groq needs its own free key; on a Mac without one, start on Apple's built-in dictation.
        dictation = DictationEngine(rawValue: d.string(forKey: "dictation") ?? "") ?? (KeychainStore.has(.groq) ? .groq : .apple)
        vocabulary = d.stringArray(forKey: "vocabulary") ?? []
        useKokoro = d.object(forKey: "useKokoro") as? Bool ?? true
        kokoroVoice = d.string(forKey: "kokoroVoice") ?? "af_heart"
        kokoroSpeed = d.object(forKey: "kokoroSpeed") as? Float ?? 1.05
        followUpListening = d.object(forKey: "followUpListening") as? Bool ?? true
        micNoiseReduction = d.bool(forKey: "micNoiseReduction")
        saveDebugSnapshots = d.bool(forKey: "saveDebugSnapshots")
    }

    private func save(_ s: Shortcut, _ key: String) {
        d.set(try? JSONEncoder().encode(s), forKey: key)
    }

    private static func load(_ key: String) -> Shortcut? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
    }
}

extension AppSettings {
    /// Fast free providers in the order they're tried (only those with a saved key): Groq, Mistral, OpenRouter.
    /// OpenRouter is used only with a ":free" model, so it can never spend credits.
    func fastProviders() -> [OpenAIChatClient] {
        guard brain == .gemini, groqFirst else { return [] }
        var out: [OpenAIChatClient] = []
        if let k = KeychainStore.get(.groq) { out.append(OpenAIChatClient(apiKey: k, provider: .groq())) }
        if let k = KeychainStore.get(.mistral) { out.append(OpenAIChatClient(apiKey: k, provider: .mistral())) }
        if let k = KeychainStore.get(.openrouter), openRouterModel.hasSuffix(":free") || openRouterModel == "openrouter/free" {
            out.append(OpenAIChatClient(apiKey: k, provider: .openRouter(model: openRouterModel)))
        }
        return out
    }
}
