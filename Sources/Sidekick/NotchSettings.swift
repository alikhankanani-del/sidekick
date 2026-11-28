import SwiftUI

/// Everything about the notch the user can personalise (Settings › Notch, or the slider icon in the notch itself).
@MainActor
final class NotchSettings: ObservableObject {
    static let shared = NotchSettings()
    private let d = UserDefaults.standard

    enum Motion: String, CaseIterable, Identifiable {
        case snappy, smooth, bouncy
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        /// Opening and closing, Dynamic Island style.
        var spring: Animation {
            switch self {
            case .snappy: return .spring(response: 0.32, dampingFraction: 0.82)
            case .smooth: return .spring(response: 0.5, dampingFraction: 0.9)
            case .bouncy: return .spring(response: 0.45, dampingFraction: 0.64)
            }
        }
    }

    /// Island floats in the menu bar like a pill (Macs without a notch); notch hugs the top edge.
    enum Shape: String, CaseIterable, Identifiable {
        case auto, island, notch
        var id: String { rawValue }
        var title: String { self == .auto ? "Automatic" : rawValue.capitalized }
    }

    /// Black like the Dynamic Island, frosted glass, or black that melts into glass when it opens.
    enum Look: String, CaseIterable, Identifiable {
        case dynamic, black, glass
        var id: String { rawValue }
        var title: String { self == .dynamic ? "Black to glass" : rawValue.capitalized }
    }

    /// What the closed Dock widget shows when nothing is going on.
    enum Preview: String, CaseIterable, Identifiable {
        case smart, clock, calendar, music, system
        var id: String { rawValue }
        var title: String {
            switch self {
            case .smart: return "Tasks, events & weather"
            case .clock: return "Clock & weather"
            case .calendar: return "Next event"
            case .music: return "Now playing"
            case .system: return "CPU, RAM & battery"
            }
        }
    }

    enum Accent: String, CaseIterable, Identifiable {
        case blue, purple, pink, orange, green, white
        var id: String { rawValue }
        var color: Color {
            switch self {
            case .blue: return Color(red: 0.2, green: 0.5, blue: 1)
            case .purple: return Color(red: 0.62, green: 0.42, blue: 1)
            case .pink: return Color(red: 1, green: 0.38, blue: 0.62)
            case .orange: return Color(red: 1, green: 0.6, blue: 0.2)
            case .green: return Color(red: 0.25, green: 0.85, blue: 0.5)
            case .white: return Color(white: 0.92)
            }
        }
    }

    enum Card: String, CaseIterable, Identifiable {
        case usage, system, activity, music, agents
        case calendar, pomodoro, weather, graphs, notes, obsidian, files, clipboard, tools, stayAwake, camera, teleprompter
        var id: String { rawValue }
        var title: String {
            switch self {
            case .usage: return "Claude usage"
            case .system: return "System"
            case .activity: return "Productivity"
            case .music: return "Now playing"
            case .agents: return "Agents"
            case .calendar: return "Calendar"
            case .pomodoro: return "Pomodoro"
            case .weather: return "Weather"
            case .graphs: return "CPU, RAM & GPU"
            case .notes: return "Notes"
            case .obsidian: return "Obsidian"
            case .files: return "File tray"
            case .clipboard: return "Clipboard"
            case .tools: return "Tools"
            case .stayAwake: return "Stay awake"
            case .camera: return "Camera mirror"
            case .teleprompter: return "Teleprompter"
            }
        }
        var symbol: String {
            switch self {
            case .usage: return "gauge.with.dots.needle.67percent"
            case .system: return "cpu"
            case .activity: return "chart.bar.fill"
            case .music: return "music.note"
            case .agents: return "sparkles"
            case .calendar: return "calendar"
            case .pomodoro: return "timer"
            case .weather: return "cloud.sun.fill"
            case .graphs: return "waveform.path.ecg"
            case .notes: return "note.text"
            case .obsidian: return "book.pages"
            case .files: return "tray.full.fill"
            case .clipboard: return "doc.on.clipboard"
            case .tools: return "square.grid.2x2"
            case .stayAwake: return "cup.and.saucer.fill"
            case .camera: return "web.camera"
            case .teleprompter: return "text.alignleft"
            }
        }
    }

    @Published var enabled: Bool { didSet { d.set(enabled, forKey: "notch.enabled") } }
    @Published var openOnHover: Bool { didSet { d.set(openOnHover, forKey: "notch.hover") } }
    /// Show the black pill at the top of the screen when nothing is happening (Macs without a notch).
    @Published var idlePill: Bool { didSet { d.set(idlePill, forKey: "notch.idlePill") } }
    /// Double-tap Control opens a typing bar from the notch instead of the floating box.
    @Published var typingBar: Bool { didSet { d.set(typingBar, forKey: "notch.typing") } }
    @Published var preview: Preview { didSet { d.set(preview.rawValue, forKey: "notch.preview") } }
    /// The open widget's section (Home, Media…), remembered between openings.
    @Published var section: String { didSet { d.set(section, forKey: "notch.section") } }
    @Published var shape: Shape { didSet { d.set(shape.rawValue, forKey: "notch.shape") } }
    @Published var look: Look { didSet { d.set(look.rawValue, forKey: "notch.look") } }
    /// Glass turns solid black on low battery (cheaper to draw, easier to read).
    @Published var solidOnLowBattery: Bool { didSet { d.set(solidOnLowBattery, forKey: "notch.solidLow") } }
    @Published var motion: Motion { didSet { d.set(motion.rawValue, forKey: "notch.motion") } }
    @Published var accent: Accent { didSet { d.set(accent.rawValue, forKey: "notch.accent") } }
    @Published var cards: [Card] { didSet { d.set(cards.map(\.rawValue), forKey: "notch.cards") } }
    @Published var notifyAgents: Bool { didSet { d.set(notifyAgents, forKey: "notch.notify.agents") } }
    @Published var notifyPower: Bool { didSet { d.set(notifyPower, forKey: "notch.notify.power") } }
    @Published var notifyFocus: Bool { didSet { d.set(notifyFocus, forKey: "notch.notify.focus") } }
    @Published var notifyCommands: Bool { didSet { d.set(notifyCommands, forKey: "notch.notify.commands") } }
    /// Live activities in the pill: focus countdown, a working agent, music.
    @Published var liveActivities: Bool { didSet { d.set(liveActivities, forKey: "notch.live") } }

    private init() {
        let d = UserDefaults.standard
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }
        enabled = bool("notch.enabled", true)
        openOnHover = bool("notch.hover", true)
        idlePill = bool("notch.idlePill", true)
        typingBar = bool("notch.typing", true)
        preview = Preview(rawValue: d.string(forKey: "notch.preview") ?? "") ?? .smart
        section = d.string(forKey: "notch.section") ?? "home"
        shape = Shape(rawValue: d.string(forKey: "notch.shape") ?? "") ?? .auto
        look = Look(rawValue: d.string(forKey: "notch.look") ?? "") ?? .glass
        solidOnLowBattery = bool("notch.solidLow", true)
        motion = Motion(rawValue: d.string(forKey: "notch.motion") ?? "") ?? .bouncy
        accent = Accent(rawValue: d.string(forKey: "notch.accent") ?? "") ?? .blue
        var shelf = (d.stringArray(forKey: "notch.cards") ?? ["music", "calendar", "usage", "weather", "files", "pomodoro", "system", "activity"]).compactMap(Card.init(rawValue:))
        // The shelf widgets arrived later: put the main ones on an existing shelf once.
        if !d.bool(forKey: "notch.cards.v2") {
            d.set(true, forKey: "notch.cards.v2")
            for c in [Card.calendar, .weather, .files, .pomodoro, .obsidian, .tools] where !shelf.contains(c) { shelf.append(c) }
            d.set(shelf.map(\.rawValue), forKey: "notch.cards")
        }
        cards = shelf
        notifyAgents = bool("notch.notify.agents", true)
        notifyPower = bool("notch.notify.power", true)
        notifyFocus = bool("notch.notify.focus", true)
        notifyCommands = bool("notch.notify.commands", true)
        liveActivities = bool("notch.live", true)
    }

    func toggle(_ card: Card) {
        if let i = cards.firstIndex(of: card) { cards.remove(at: i) } else { cards.append(card) }
    }

    func move(_ card: Card, by offset: Int) {
        guard let i = cards.firstIndex(of: card) else { return }
        let j = min(max(i + offset, 0), cards.count - 1)
        cards.swapAt(i, j)
    }
}

/// Settings › Chat Bar.
struct NotchSettingsSection: View {
    @ObservedObject var s = NotchSettings.shared

    var body: some View {
        Section("Chat bar") {
            Toggle("Pressing Option twice opens the chat at the top of the screen", isOn: $s.typingBar)
            Text("Off: Option twice opens a small floating box next to the pointer instead.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Motion", selection: $s.motion) { ForEach(NotchSettings.Motion.allCases) { Text($0.title).tag($0) } }
            Picker("Accent", selection: $s.accent) { ForEach(NotchSettings.Accent.allCases) { Text($0.rawValue.capitalized).tag($0) } }
        }
        Section("Notices") {
            Toggle("Tell me when agents finish or need me", isOn: $s.notifyAgents)
            Toggle("Show instant commands (“Opening YouTube”)", isOn: $s.notifyCommands)
        }
    }
}
