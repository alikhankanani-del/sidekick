import AppKit
import SwiftUI

private let studioNote = "local.sidekick.companion.studio"

/// Sidekick as an app of its own: one dark window where everything is set up. Dock, Companion and Keyboard each get
/// a designed page; the remaining settings are grouped on a few more tabs.
@MainActor
final class Studio: NSObject, NSWindowDelegate {
    static let shared = Studio()
    let model = StudioModel()
    private var window: NSWindow?
    weak var app: AppDelegate?

    override init() {
        super.init()
        // Lets a script on this Mac switch tabs (used to check each page after a change).
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name(studioNote), object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                if note.object as? String == "close" { Studio.shared.window?.close() }
                if let tab = (note.object as? String).flatMap(StudioTab.init(rawValue:)) { Studio.shared.open(tab) }
            }
        }
    }

    func open(_ tab: StudioTab? = nil) {
        if let tab { model.tab = tab }
        // Each time the window comes up (not when it's already open), the splash plays first.
        if window?.isVisible != true {
            SplashOrb.prepare()
            model.reveal = 0
            model.splash = true
        }
        if window == nil { build() }
        // A regular app while the window is open: it has a Dock icon and comes up in ⌘Tab.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func build() {
        guard let app else { return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = AppBrand.name
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(red: 0.035, green: 0.035, blue: 0.05, alpha: 1)
        w.minSize = NSSize(width: 1080, height: 660)
        w.isReleasedWhenClosed = false
        w.delegate = self
        let root = StudioRoot(model: model)
            .environmentObject(app.model)
            .environmentObject(app.settings)
            .environmentObject(app.voice)
            .environmentObject(app)
        w.contentView = NSHostingView(rootView: root)
        w.center()
        w.setFrameAutosaveName("SidekickStudio")
        window = w
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

enum StudioTab: String, CaseIterable, Identifiable {
    case companion, assistant, chatBar, history, general
    static var shown: [StudioTab] { allCases }
    var id: String { rawValue }
    var title: String {
        switch self {
        case .companion: return "Companion"
        case .assistant: return "Assistant"
        case .chatBar: return "Chat Bar"
        case .history: return "History"
        case .general: return "General"
        }
    }
    var symbol: String {
        switch self {
        case .companion: return "cursorarrow.rays"
        case .assistant: return "brain.head.profile"
        case .chatBar: return "capsule.fill"
        case .history: return "clock.arrow.circlepath"
        case .general: return "gearshape.fill"
        }
    }
    var subtitle: String {
        switch self {
        case .companion: return "How your companion looks, listens and talks"
        case .assistant: return "The brain, prompts, memory and safety"
        case .chatBar: return "The chat bar you open by pressing Option twice"
        case .history: return "Everything you've asked, and what Sidekick said"
        case .general: return "Shortcuts and permissions"
        }
    }
}

@MainActor
final class StudioModel: ObservableObject {
    @Published var tab: StudioTab = .companion
    @Published var splash = false
    /// How far the app has unfolded out of the orb (1 = fully shown).
    @Published var reveal = 1.0
}

// MARK: - Design tokens

enum StudioStyle {
    static let bg = Color(red: 0.067, green: 0.067, blue: 0.071)
    static let panel = Color.white.opacity(0.045)
    static let stroke = Color.white.opacity(0.08)
    static let dim = Color.white.opacity(0.55)
    @MainActor static var accent: Color { NotchSettings.shared.accent.color }
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.82)
}

// MARK: - Root

struct StudioRoot: View {
    @ObservedObject var model: StudioModel
    @ObservedObject private var island = NotchSettings.shared
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 0) {
            // One tab in the Dock-only app: no sidebar, the Dock page fills the window.
            if StudioTab.shown.count > 1 { sidebar }
            ZStack {
                ForEach(StudioTab.allCases) { tab in
                    if tab == model.tab {
                        page(tab)
                            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 14)), removal: .opacity))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(StudioStyle.spring, value: model.tab)
        }
        .mask(UnfoldMask(progress: model.reveal))
        .scaleEffect(0.94 + 0.06 * model.reveal)
        .background(StudioBackdrop(accent: island.accent.color))
        .overlay {
            if model.splash {
                StudioSplash(unfold: { withAnimation(.timingCurve(0.6, 0, 0.2, 1, duration: 0.85)) { model.reveal = 1 } },
                             done: { model.splash = false; SplashOrb.release() })
                    .transition(.identity)
            }
        }
        .foregroundColor(.white)
        .environment(\.font, AppFont.ui(13))
        .environment(\.colorScheme, .dark)
        .tint(island.accent.color)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(nsImage: SidekickGlyph.image(26)).renderingMode(.template)
                    .foregroundColor(island.accent.color)
                Text(AppBrand.name).font(AppFont.ui(19, .bold))
            }
            .padding(.leading, 10)
            .padding(.top, 44)
            .padding(.bottom, 22)
            ForEach(StudioTab.shown) { tab in
                if tab == .assistant {
                    Text("more").font(AppFont.mono(11, .medium)).foregroundColor(.white.opacity(0.35))
                        .padding(.leading, 12).padding(.top, 16).padding(.bottom, 4)
                }
                tabButton(tab)
            }
            Spacer()
            Text("⌘esc stops sidekick").font(AppFont.mono(10.5)).foregroundColor(.white.opacity(0.3))
                .padding(.leading, 12).padding(.bottom, 16)
        }
        .padding(.horizontal, 12)
        .frame(width: 228)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.black.opacity(0.28))
        .overlay(Rectangle().fill(StudioStyle.stroke).frame(width: 1), alignment: .trailing)
    }

    private func tabButton(_ tab: StudioTab) -> some View {
        let on = model.tab == tab
        let accent = island.accent.color
        return Button { withAnimation(StudioStyle.spring) { model.tab = tab } } label: {
            HStack(spacing: 11) {
                Image(systemName: tab.symbol).font(AppFont.ui(13, .semibold))
                    .foregroundColor(on ? .white : accent.opacity(0.9))
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? accent : Color.white.opacity(0.06)))
                Text(tab.title).font(AppFont.ui(13.5, on ? .semibold : .medium))
                    .foregroundColor(on ? .white : .white.opacity(0.68))
                Spacer()
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background {
                if on {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.white.opacity(0.1), lineWidth: 1))
                        .matchedGeometryEffect(id: "tab", in: selection)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func page(_ tab: StudioTab) -> some View {
        switch tab {
        case .companion: StudioCompanionPage()
        case .assistant: StudioFormPage(tab: tab, parts: [.ai, .polish, .voiceMemory, .obsidian, .localModel, .safety])
        case .chatBar: StudioFormPage(tab: tab, parts: [.notch])
        case .history: StudioHistoryPage()
        case .general: StudioFormPage(tab: tab, parts: [.shortcuts, .permissions])
        }
    }
}

/// The window's ground: one flat colour.
struct StudioBackdrop: View {
    let accent: Color
    var body: some View { StudioStyle.bg.ignoresSafeArea() }
}

// MARK: - Building blocks

/// A page: big title, subtitle, then the content in a scroll view.
struct StudioPage<Trailing: View, Content: View>: View {
    let tab: StudioTab
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tab.title).font(AppFont.ui(30, .bold))
                        Text(tab.subtitle).font(AppFont.ui(13.5)).foregroundColor(StudioStyle.dim)
                    }
                    Spacer()
                    trailing
                }
                content
            }
            .padding(.horizontal, 34)
            .padding(.top, 42)
            .padding(.bottom, 40)
            .frame(maxWidth: 1000, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
    }
}

extension StudioPage where Trailing == EmptyView {
    init(tab: StudioTab, @ViewBuilder content: () -> Content) {
        self.tab = tab
        self.trailing = EmptyView()
        self.content = content()
    }
}

/// A rounded glass card with a small header.
struct StudioCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(AppFont.ui(12, .bold)).foregroundColor(StudioStyle.accent)
                Text(title.lowercased()).font(AppFont.mono(11.5, .medium)).foregroundColor(.white.opacity(0.55))
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(StudioStyle.panel))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(StudioStyle.stroke, lineWidth: 1))
    }
}

/// Label on the left, control on the right.
struct StudioRow<Control: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(AppFont.ui(13.5, .medium))
                if let detail { Text(detail).font(AppFont.ui(11.5)).foregroundColor(.white.opacity(0.45)).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            control
        }
    }
}

/// An on/off switch in the accent colour.
struct StudioSwitch: View {
    @Binding var isOn: Bool
    var body: some View {
        let accent = StudioStyle.accent
        Button { withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) { isOn.toggle() } } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? AnyShapeStyle(accent) : AnyShapeStyle(Color.white.opacity(0.12)))
                    .frame(width: 40, height: 23)
                Circle().fill(.white).frame(width: 19, height: 19).padding(2)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            }
        }
        .buttonStyle(.plain)
    }
}

/// A switch row.
struct StudioToggle: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var body: some View { StudioRow(title: title, detail: detail) { StudioSwitch(isOn: $isOn) } }
}

/// Pill choices for a small set of options.
struct StudioChips<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String
    var symbol: ((T) -> String)? = nil
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { o in
                let on = o == selection
                Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { selection = o } } label: {
                    HStack(spacing: 5) {
                        if let symbol { Image(systemName: symbol(o)).font(AppFont.ui(10.5, .bold)) }
                        Text(label(o)).font(AppFont.ui(12, .semibold))
                    }
                    .foregroundColor(on ? .white : .white.opacity(0.6))
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background {
                        if on {
                            Capsule().fill(StudioStyle.accent)
                                .matchedGeometryEffect(id: "chip", in: ns)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().stroke(StudioStyle.stroke, lineWidth: 1))
    }
}

/// A slider with its value beside it.
struct StudioSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var format: (Double) -> String = { String(format: "%.0f", $0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(AppFont.ui(13.5, .medium))
                Spacer()
                Text(format(value)).font(AppFont.ui(12, .semibold).monospacedDigit()).foregroundColor(StudioStyle.accent)
            }
            if let step { Slider(value: $value, in: range, step: step) } else { Slider(value: $value, in: range) }
        }
    }
}

/// Round colour swatches plus the system colour picker.
struct StudioSwatches: View {
    @Binding var hex: String
    let swatches: [String]
    var allowsNone = false
    var size: CGFloat = 24

    var body: some View {
        HStack(spacing: 8) {
            if allowsNone {
                swatch(nil)
            }
            ForEach(swatches, id: \.self) { swatch($0) }
            ColorPicker("", selection: Binding(get: { Color(hex: hex) ?? .white }, set: { hex = $0.hexString }), supportsOpacity: false)
                .labelsHidden()
                .frame(width: size + 6)
        }
    }

    private func swatch(_ h: String?) -> some View {
        let on = (h ?? "") == hex
        return Button { withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { hex = h ?? "" } } label: {
            ZStack {
                if let h, let c = Color(hex: h) {
                    Circle().fill(c)
                } else {
                    Circle().fill(Color.white.opacity(0.08))
                    Image(systemName: "slash.circle").font(AppFont.ui(size * 0.55)).foregroundColor(.white.opacity(0.5))
                }
                Circle().stroke(.white, lineWidth: on ? 2 : 0).padding(-3)
            }
            .frame(width: size, height: size)
            .scaleEffect(on ? 1.08 : 1)
        }
        .buttonStyle(.plain)
    }
}

/// A button in the Studio style.
struct StudioButton: View {
    let title: String
    var symbol: String? = nil
    var prominent = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(AppFont.ui(11.5, .bold)) }
                Text(title).font(AppFont.ui(12.5, .semibold))
            }
            .padding(.horizontal, 13).padding(.vertical, 7)
            .background(Capsule().fill(prominent ? AnyShapeStyle(StudioStyle.accent) : AnyShapeStyle(Color.white.opacity(0.08))))
            .overlay(Capsule().stroke(.white.opacity(prominent ? 0.25 : 0.08), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The remaining settings, grouped, in the system's form style on the dark backdrop.
struct StudioFormPage: View {
    let tab: StudioTab
    let parts: Set<SettingsPart>

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(tab.title).font(AppFont.ui(30, .bold))
                Text(tab.subtitle).font(AppFont.ui(13.5)).foregroundColor(StudioStyle.dim)
            }
            .padding(.horizontal, 34)
            .padding(.top, 42)
            .padding(.bottom, 4)
            SettingsView(parts: parts)
                .padding(.horizontal, 14)
            if tab == .general {
                HStack {
                    LaunchAtLoginToggle()
                    Spacer()
                    StudioButton(title: "Take the welcome tour", symbol: "map") { Studio.shared.app?.startTour() }
                    StudioButton(title: "Quit Sidekick", symbol: "power") { NSApp.terminate(nil) }
                }
                .padding(.horizontal, 34).padding(.vertical, 16)
            }
        }
        .frame(maxWidth: 1000, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
    }
}
