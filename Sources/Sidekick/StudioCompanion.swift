import AppKit
import SwiftUI

/// The Companion tab: a live companion acting out listening, thinking and talking, and everything about it.
struct StudioCompanionPage: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var app: AppDelegate
    @ObservedObject private var look = CompanionLook.shared
    @StateObject private var demo = CompanionDemo()

    var body: some View {
        StudioPage(tab: .companion) {
            StudioRow(title: "Next to my cursor") { StudioSwitch(isOn: $settings.showCompanion) }
                .frame(width: 210)
        } content: {
            stage
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) { lookCard; presence }
                VStack(spacing: 16) { talking; voice }
            }
        }
        .onAppear { demo.start() }
        .onDisappear { demo.stop() }
    }

    private var stage: some View {
        ZStack {
            Color(white: 0.1)
            // A faint window, so the companion has something to sit over.
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.035))
                .overlay(alignment: .top) {
                    HStack(spacing: 6) { ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.5)).frame(width: 8, height: 8) }; Spacer() }
                        .padding(10)
                }
                .frame(width: 420, height: 170)
                .offset(x: -150, y: 10)
            CompanionView(state: demo.state)
                .allowsHitTesting(false)
                .offset(x: 120, y: 20)
            VStack {
                Spacer()
                HStack(spacing: 8) {
                    ForEach(CompanionDemo.Step.allCases, id: \.self) { s in
                        Text(s.title).font(AppFont.ui(11, .semibold))
                            .foregroundColor(demo.step == s ? .white : .white.opacity(0.4))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Capsule().fill(demo.step == s ? look.color.opacity(0.85) : Color.white.opacity(0.06)))
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: demo.step)
                .padding(.bottom, 14)
            }
        }
        .frame(height: 280)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(StudioStyle.stroke, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
    }

    private var lookCard: some View {
        StudioCard(title: "Look", symbol: "paintbrush.fill") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Colour").font(AppFont.ui(13.5, .medium))
                StudioSwatches(hex: $look.hex, swatches: CompanionLook.swatches, size: 22)
            }
            StudioSlider(title: "Pointer size", value: $look.pointerScale, range: 0.8...1.8, format: { String(format: "%.1f×", $0) })
            StudioRow(title: "Bubble") {
                StudioChips(options: CompanionLook.Bubble.allCases, selection: $look.bubble, label: { $0.title })
            }
            StudioSlider(title: "Caption text", value: $look.textSize, range: 11...18, step: 0.5, format: { String(format: "%.1f pt", $0) })
        }
    }

    private var presence: some View {
        StudioCard(title: "Presence", symbol: "sparkles") {
            StudioToggle(title: "Fly in when Sidekick starts", detail: "Whips in from the edge of the screen to your cursor, silently", isOn: $settings.greetOnLaunch)
            StudioToggle(title: "Let spoken requests do things", detail: "“Open Safari”, “click Save”: always with your approval", isOn: $settings.companionActions)
            StudioToggle(title: "Save what it sees, for troubleshooting", detail: "Stays on this Mac", isOn: $settings.saveDebugSnapshots)
        }
    }

    private var talking: some View {
        StudioCard(title: "Listening", symbol: "mic.fill") {
            StudioToggle(title: "Hold keys to talk", isOn: $settings.modifierPushToTalk)
            if settings.modifierPushToTalk {
                StudioRow(title: "Keys to hold") {
                    Picker("", selection: $settings.holdKeys) { ForEach(HoldKeys.allCases) { Text($0.label).tag($0) } }
                        .labelsHidden().frame(width: 190)
                }
                if !app.modifierPushToTalkActive {
                    HStack {
                        Text("Needs Input Monitoring").font(AppFont.ui(12)).foregroundColor(.orange)
                        Spacer()
                        StudioButton(title: "Allow", symbol: "lock.open.fill") {
                            ModifierPushToTalk.requestPermission()
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
                        }
                    }
                }
            }
            StudioToggle(title: "Keep listening after it replies", detail: "Just keep talking for a follow-up", isOn: $settings.followUpListening)
            StudioToggle(title: "Microphone noise reduction", isOn: $settings.micNoiseReduction)
            StudioRow(title: "Dictation") {
                StudioChips(options: DictationEngine.allCases, selection: $settings.dictation, label: { $0 == .groq ? "Groq" : "Apple" })
            }
        }
        .animation(StudioStyle.spring, value: settings.modifierPushToTalk)
    }

    private var voice: some View {
        StudioCard(title: "Voice", symbol: "waveform") {
            StudioToggle(title: "Speak replies out loud", detail: "Only for questions you ask out loud. Typed questions are answered in text.", isOn: $settings.voiceReplies)
            if KokoroVoice.shared.isInstalled {
                StudioToggle(title: "Natural voice (Kokoro)", detail: "Runs on this Mac", isOn: $settings.useKokoro)
            }
            if settings.useKokoro && KokoroVoice.shared.isInstalled {
                StudioRow(title: "Voice") {
                    Picker("", selection: $settings.kokoroVoice) { ForEach(KokoroVoice.recommendedVoices, id: \.id) { Text($0.name).tag($0.id) } }
                        .labelsHidden().frame(width: 190)
                }
                StudioSlider(title: "Speed", value: Binding(get: { Double(settings.kokoroSpeed) }, set: { settings.kokoroSpeed = Float($0) }), range: 0.8...1.3, format: { String(format: "%.2f×", $0) })
            } else {
                StudioRow(title: "Voice") {
                    Picker("", selection: $settings.voiceIdentifier) {
                        Text("Automatic").tag(String?.none)
                        ForEach(SpeechOutput.availableVoices(), id: \.identifier) { v in Text(v.name).tag(Optional(v.identifier)) }
                    }
                    .labelsHidden().frame(width: 190)
                }
                StudioSlider(title: "Speed", value: Binding(get: { Double(settings.speechRate) }, set: { settings.speechRate = Float($0) }), range: 0.4...0.62, format: { String(format: "%.2f", $0) })
            }
            HStack {
                Spacer()
                StudioButton(title: "Hear it", symbol: "play.fill", prominent: true) {
                    let speech = app.companion.speech
                    speech.useKokoro = settings.useKokoro
                    speech.kokoroVoice = settings.kokoroVoice
                    speech.kokoroSpeed = settings.kokoroSpeed
                    speech.voiceIdentifier = settings.voiceIdentifier
                    speech.rate = settings.speechRate
                    Task { await speech.speak("Hey, I'm Sidekick. Hold the keys and ask me anything about your screen.") }
                }
            }
        }
    }
}

/// Plays the companion's states on a loop for the preview.
@MainActor
final class CompanionDemo: ObservableObject {
    enum Step: CaseIterable { case listening, thinking, talking
        var title: String { switch self { case .listening: return "Listening"; case .thinking: return "Thinking"; case .talking: return "Talking" } }
    }
    let state = CompanionState()
    @Published var step = Step.listening
    private var timer: Timer?
    private var t = 0.0
    private let line = "That button opens your downloads. Want me to show you?"

    func start() {
        state.bubbleOnLeft = false
        state.bubbleAbove = false
        set(.listening)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func set(_ s: Step) {
        step = s
        t = 0
        switch s {
        case .listening:
            state.mode = .listening
            state.caption = "what colours suit my keyboard tonight"
            state.spokenCount = state.caption.count
            state.showCaption = true
        case .thinking:
            state.mode = .thinking
            state.caption = "Thinking…"
            state.showCaption = false
        case .talking:
            state.mode = .speaking
            state.caption = line
            state.previousCaption = ""
            state.spokenCount = 0
            state.captionID += 1
            state.showCaption = true
        }
    }

    private func tick() {
        t += 0.06
        switch step {
        case .listening:
            state.level = Float(0.25 + 0.6 * abs(sin(t * 7)) * abs(sin(t * 2.3)))
            if t > 2.6 { set(.thinking) }
        case .thinking:
            if t > 1.8 { set(.talking) }
        case .talking:
            let target = min(Int(t * 16), line.count)
            if target != state.spokenCount { state.spokenCount = target; if target % 5 == 0 { state.wordPulse.toggle() } }
            if t > 6 { set(.listening) }
        }
    }
}
