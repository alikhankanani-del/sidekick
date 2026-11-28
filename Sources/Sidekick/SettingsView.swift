import AVFoundation
import SidekickCore
import Speech
import SwiftUI

/// Groups of settings, so the Sidekick app can show each group on its own tab.
enum SettingsPart: CaseIterable {
    case ai, notch, obsidian, voiceMemory, localModel, companion
    case shortcuts, polish, safety, appearance, permissions
}

struct SettingsView: View {
    /// Which groups to show (all by default).
    var parts: Set<SettingsPart> = Set(SettingsPart.allCases)
    @EnvironmentObject var model: AssistantModel
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var app: AppDelegate
    @StateObject private var perms = Local(PermissionState())

    var body: some View {
        Form {
            if parts.contains(.ai) { AISection() }
            if parts.contains(.notch) { NotchSettingsSection() }
            if parts.contains(.obsidian) { ObsidianSettingsSection() }
            if parts.contains(.voiceMemory) { VoiceMemorySection() }

            if parts.contains(.localModel) {
            Section("Local model") {
                Picker("Model", selection: $settings.model) {
                    if !model.models.contains(where: { $0.name == settings.model }) {
                        Text("\(settings.model) (not installed)").tag(settings.model)
                    }
                    ForEach(model.models, id: \.name) { m in
                        Text("\(m.name)  ·  \(ByteCountFormatter.string(fromByteCount: m.size, countStyle: .file))").tag(m.name)
                    }
                }
                HStack {
                    statusText
                    Spacer()
                    Button("Refresh") { Task { await model.refreshModels() } }.controlSize(.small)
                }
                Toggle("Let the model reason first (slower, sometimes smarter)", isOn: $settings.think)
                Picker("Keep model in memory", selection: $settings.keepLoaded) {
                    ForEach(KeepLoaded.allCases) { Text($0.label).tag($0) }
                }
                Text("Runs only on this Mac via Ollama at 127.0.0.1. Cloud models are hidden and refused.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            }

            if parts.contains(.companion) {
            Section("Companion") {
                Toggle("Show the companion next to my cursor", isOn: $settings.showCompanion)
                LaunchAtLoginToggle()
                HStack {
                    Toggle("Hold \(settings.holdKeys.symbol) to talk", isOn: $settings.modifierPushToTalk)
                    Spacer()
                    if settings.modifierPushToTalk {
                        if app.modifierPushToTalkActive {
                            Label("Active", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                        } else {
                            Button("Allow Input Monitoring") {
                                ModifierPushToTalk.requestPermission()
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!)
                            }
                            .controlSize(.small)
                            Button("Retry") { app.updateModifierPushToTalk() }.controlSize(.small)
                        }
                    }
                }
                if settings.modifierPushToTalk {
                    Picker("Keys to hold", selection: $settings.holdKeys) {
                        ForEach(HoldKeys.allCases) { Text($0.label).tag($0) }
                    }
                    if settings.holdKeys == .fn {
                        Text("If macOS also starts its own dictation or emoji picker, set System Settings › Keyboard › “Press 🌐 key to” to “Do Nothing”.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("You can always hold \(settings.summonShortcut.display) to talk too (no permission needed). A quick tap opens this panel. Change it under Shortcuts.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Say hello when Sidekick starts", isOn: $settings.greetOnLaunch)
                Button("Take the welcome tour again") { app.startTour() }
                Toggle("Speak replies out loud", isOn: $settings.voiceReplies)
                Toggle("Keep listening a few seconds after replying (just keep talking)", isOn: $settings.followUpListening)
                Toggle("Microphone noise reduction (try it if dictation mishears you)", isOn: $settings.micNoiseReduction)
                Toggle("Save what Sidekick sees, for troubleshooting pointing (stays on this Mac)", isOn: $settings.saveDebugSnapshots)
                Toggle("Natural voice (Kokoro, runs on this Mac)", isOn: $settings.useKokoro)
                    .disabled(!KokoroVoice.shared.isInstalled)
                if settings.useKokoro && KokoroVoice.shared.isInstalled {
                    Picker("Voice", selection: $settings.kokoroVoice) {
                        ForEach(KokoroVoice.recommendedVoices, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    HStack {
                        Text("Speed")
                        Slider(value: $settings.kokoroSpeed, in: 0.8...1.3)
                        testButton
                    }
                } else {
                    Picker("Voice", selection: $settings.voiceIdentifier) {
                        Text("Automatic (best installed)").tag(String?.none)
                        ForEach(SpeechOutput.availableVoices(), id: \.identifier) { v in
                            Text("\(v.name) (\(v.language))\(v.quality == .enhanced || v.quality == .premium ? " ★" : "")").tag(Optional(v.identifier))
                        }
                    }
                    HStack {
                        Text("Speed")
                        Slider(value: $settings.speechRate, in: 0.4...0.62)
                        testButton
                    }
                    if !KokoroVoice.shared.isInstalled {
                        Text("The natural Kokoro voice isn't installed (see README).").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle("Let spoken requests do things (\"open Safari\"), with approvals", isOn: $settings.companionActions)
                Toggle("Hand small jobs to Claude when I say “ask Claude…”", isOn: $settings.claudeBridge)
                    .disabled(!ClaudeBridge.isInstalled)
                Text(ClaudeBridge.isInstalled
                     ? "Uses Claude Code on this Mac with the smallest model (Haiku), no tools and a 2¢ cap per request. On a Claude subscription it counts toward your plan's usage limits; it costs money only if Claude Code is signed in with an API key. Only a short description of your screen and any selected text are sent, never a screenshot."
                     : "Install Claude Code to use this.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            }

            if parts.contains(.shortcuts) {
            Section("Shortcuts") {
                LabeledContent("Talk (hold) · chat panel (tap)") { ShortcutRecorder(shortcut: $settings.summonShortcut, fallback: .defaultSummon) }
                LabeledContent("Stop Sidekick") { ShortcutRecorder(shortcut: $settings.stopShortcut, fallback: .defaultStop) }
            }
            }

            if parts.contains(.polish) { PromptPolishSection() }

            if parts.contains(.safety) {
            Section("Safety") {
                Toggle("Autopilot: let tasks run without asking at every step", isOn: $settings.autopilot)
                Text(settings.autopilot
                     ? "Sidekick opens apps and sites, clicks around, scrolls and types searches on its own. It still always asks before sending, posting, buying, deleting, signing in, accepting or allowing things, typing passwords or long text, anything in Settings, password apps or Terminal, changing files and running commands, and it checks in after 30 steps."
                     : "Clicking, typing, key presses, quitting apps, file changes and commands always ask first.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Also ask before opening apps, links and scrolling", isOn: $settings.askForLowRisk)
                Stepper("Max steps per task: \(settings.maxSteps)", value: $settings.maxSteps, in: 3...40)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Folders Sidekick may read and change")
                    if settings.approvedFolders.isEmpty {
                        Text("None yet: file tools are disabled.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(settings.approvedFolders, id: \.self) { f in
                        HStack {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                            Text(PathSandbox.display(f)).font(.callout).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button { settings.approvedFolders.removeAll { $0 == f } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).help("Remove access")
                        }
                    }
                    Button("Add Folder…", action: addFolder).controlSize(.small)
                }
            }
            }

            if parts.contains(.appearance) {
            Section("Appearance & voice") {
                Picker("Theme", selection: $settings.theme) {
                    ForEach(Theme.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Send automatically when I stop speaking", isOn: $settings.voiceAutoSend)
            }
            }

            if parts.contains(.permissions) {
            Section("Permissions") {
                PermissionRow(name: "Accessibility", detail: "Click, type, read UI elements", granted: perms.value.accessibility,
                              request: Permissions.requestAccessibility, pane: "Privacy_Accessibility")
                PermissionRow(name: "Screen Recording", detail: "Read text on screen", granted: perms.value.screen,
                              request: Permissions.requestScreenRecording, pane: "Privacy_ScreenCapture")
                PermissionRow(name: "Input Monitoring", detail: "Optional: hold-to-talk also works with Accessibility alone", granted: perms.value.inputMonitoring || perms.value.accessibility,
                              request: { ModifierPushToTalk.requestPermission() }, pane: "Privacy_ListenEvent")
                PermissionRow(name: "Microphone", detail: "Voice input", granted: perms.value.mic,
                              request: { Task { _ = await AVCaptureDevice.requestAccess(for: .audio); perms.value.refresh() } },
                              pane: "Privacy_Microphone")
                PermissionRow(name: "Speech Recognition", detail: "On-device dictation", granted: perms.value.speech,
                              request: { SFSpeechRecognizer.requestAuthorization { _ in } }, pane: "Privacy_SpeechRecognition")
                HStack {
                    Text("Browser reading asks for Automation access the first time.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Recheck") { perms.value.refresh() }.controlSize(.small)
                }
            }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear { perms.value.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in perms.value.refresh() }
    }

    private var testButton: some View {
        Button("Test") {
            let speech = app.companion.speech
            speech.useKokoro = settings.useKokoro
            speech.kokoroVoice = settings.kokoroVoice
            speech.kokoroSpeed = settings.kokoroSpeed
            speech.voiceIdentifier = settings.voiceIdentifier
            speech.rate = settings.speechRate
            Task { await speech.speak("Hey, I'm Sidekick. Hold Control and Option, and ask me anything about what's on your screen.") }
        }
        .controlSize(.small)
    }

    @ViewBuilder private var statusText: some View {
        switch model.ollama {
        case .ok(let v): Label("Ollama \(v) running · \(model.models.count) local models", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
        case .down(let msg): Label(msg, systemImage: "xmark.circle.fill").foregroundStyle(.red).font(.caption)
        case .unknown: Text("Checking Ollama…").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Allow Access"
        panel.message = "Sidekick will be able to read, create and move files in this folder (with your approval for changes)."
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            guard url.path != "/" else { return }
            if !settings.approvedFolders.contains(url.path) { settings.approvedFolders.append(url.path) }
        }
    }
}

struct PermissionState {
    var accessibility = false, screen = false, mic = false, speech = false, inputMonitoring = false
    mutating func refresh() {
        accessibility = Permissions.accessibility
        screen = Permissions.screenRecording
        mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        speech = SFSpeechRecognizer.authorizationStatus() == .authorized
        inputMonitoring = ModifierPushToTalk.hasPermission
    }
}

struct PermissionRow: View {
    let name: String
    let detail: String
    let granted: Bool
    let request: () -> Void
    let pane: String

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(granted ? .green : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("Request") { request() }.controlSize(.small)
                Button("Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                }
                .controlSize(.small)
            }
        }
    }
}

struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut
    let fallback: Shortcut
    @StateObject private var recording = Local(false)
    @StateObject private var monitor = Local<Any?>(nil)

    var body: some View {
        HStack(spacing: 6) {
            Button(recording.value ? "Press a shortcut…" : shortcut.display) { recording.value ? stop() : start() }
                .font(.system(.body, design: .rounded))
                .frame(minWidth: 110)
            if shortcut != fallback && !recording.value {
                Button { shortcut = fallback } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.plain).help("Reset to \(fallback.display)")
            }
        }
        .onDisappear { if recording.value { stop() } }
    }

    private func start() {
        recording.value = true
        NotificationCenter.default.post(name: .sidekickSuspendHotKeys, object: nil)
        monitor.value = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53, mods.isEmpty { stop(); return nil }  // Esc cancels
            // Require a modifier other than Shift, so normal typing never triggers it.
            guard !mods.subtracting(.shift).isEmpty else { NSSound.beep(); return nil }
            shortcut = Shortcut(event: event)
            stop()
            return nil
        }
    }

    private func stop() {
        if let m = monitor.value { NSEvent.removeMonitor(m) }
        monitor.value = nil
        recording.value = false
        NotificationCenter.default.post(name: .sidekickResumeHotKeys, object: nil)
    }
}
