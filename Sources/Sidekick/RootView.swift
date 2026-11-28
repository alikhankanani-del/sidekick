import SidekickCore
import SwiftUI

enum Screen: String { case chat, history, settings, welcome }

struct RootView: View {
    @EnvironmentObject var model: AssistantModel
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var voice: VoiceInput
    @EnvironmentObject var app: AppDelegate
    @StateObject private var screen = Local<Screen>(.chat)

    var body: some View {
        VStack(spacing: 0) {
            header
            indicators
            Divider().opacity(0.4)
            switch screen.value {
            case .chat: ChatView()
            case .history: HistoryView(onOpen: { screen.value = .chat })
            case .settings: SettingsView()
            case .welcome: WelcomeView()
            }
        }
        .frame(minWidth: 360, minHeight: 380)
        .preferredColorScheme(settings.theme.colorScheme)
        .onReceive(NotificationCenter.default.publisher(for: .sidekickShowScreen)) { note in
            if let s = (note.object as? String).flatMap(Screen.init(rawValue:)) { screen.value = s }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(companionAccent, in: RoundedRectangle(cornerRadius: 7))
            Text(screen.value == .chat ? "Sidekick" : screen.value.rawValue.capitalized)
                .font(.headline)
            modelBadge
            Spacer()
            HeaderButton(symbol: "square.and.pencil", help: "New chat (⌘N)") { model.newChat(); screen.value = .chat }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(model.isRunning)
            HeaderButton(symbol: "clock.arrow.circlepath", help: "History", active: screen.value == .history) {
                screen.value = screen.value == .history ? .chat : .history
            }
            HeaderButton(symbol: "gearshape", help: "Settings (⌘,)", active: screen.value == .settings) {
                screen.value = screen.value == .settings ? .chat : .settings
            }
            .keyboardShortcut(",", modifiers: .command)
            HeaderButton(symbol: "xmark", help: "Hide (Esc)") { app.hidePanel() }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var modelBadge: some View {
        let (color, text): (Color, String) = switch model.ollama {
        case .ok: (.green, settings.model)
        case .down: (.red, "Ollama offline")
        case .unknown: (.gray, settings.model)
        }
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.caption).lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .help(model.ollama == .unknown ? "Checking Ollama…" : {
            if case .down(let msg) = model.ollama { return msg }
            if case .ok(let v) = model.ollama { return "Local model via Ollama \(v) — nothing leaves this Mac" }
            return ""
        }())
    }

    @ViewBuilder private var indicators: some View {
        if voice.isListening || model.isCapturing || app.hotKeyProblem != nil {
            HStack(spacing: 6) {
                if voice.isListening { IndicatorPill(symbol: "mic.fill", text: "Listening", color: .red, pulsing: true) }
                if model.isCapturing { IndicatorPill(symbol: "eye.fill", text: "Reading screen", color: .purple, pulsing: true) }
                if let problem = app.hotKeyProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).lineLimit(2)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
    }
}

struct HeaderButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void
    @StateObject private var hover = Local(false)

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 24)
                .foregroundStyle(active ? Color.accentColor : .secondary)
                .background(hover.value || active ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hover.value = $0 }
        .help(help)
    }
}

struct IndicatorPill: View {
    let symbol: String
    let text: String
    let color: Color
    var pulsing = false
    @StateObject private var on = Local(false)

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(on.value ? 1 : 0.7), in: Capsule())
            .onAppear {
                guard pulsing else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever()) { on.value = true }
            }
    }
}

/// View-local state. The macOS 27 SDK implements `@State` as a macro whose plugin ships only with
/// full Xcode, so this project (built with the Command Line Tools) uses `@StateObject` + this box instead.
final class Local<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}
