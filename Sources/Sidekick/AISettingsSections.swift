import ServiceManagement
import SidekickCore
import SwiftUI

/// Settings › AI: which brain answers, the free API keys (stored in the Keychain), and connection tests.
struct AISection: View {
    @EnvironmentObject var settings: AppSettings
    @StateObject private var geminiDraft = Local("")
    @StateObject private var groqDraft = Local("")
    @StateObject private var mistralDraft = Local("")
    @StateObject private var openRouterDraft = Local("")
    @StateObject private var status = Local<[String: String]>([:])
    @StateObject private var refresh = Local(0)
    /// "": not checked yet. Otherwise what the last check of Codex found.
    @StateObject private var chatgpt = Local("")

    /// Looks for Codex and asks it whether it is signed in (off the main thread: it starts a process).
    private func checkChatGPT() {
        chatgpt.value = "Checking…"
        let box = chatgpt
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Codex.executable == nil ? "Codex isn't installed yet (step 1 below)"
                : Codex.signedIn() ? "Ready: Codex is installed and signed in" : "Codex is installed but not signed in (step 2 below)"
            DispatchQueue.main.async { box.value = result }
        }
    }

    var body: some View {
        Section("AI") {
            Picker("Brain", selection: $settings.brain) {
                ForEach(Brain.allCases) { Text($0.label).tag($0) }
            }
            if settings.brain == .chatgpt {
                HStack {
                    Text(chatgpt.value.isEmpty ? "Not checked yet" : chatgpt.value)
                        .foregroundStyle(chatgpt.value.hasPrefix("Ready") ? Color.green : Color.secondary)
                    Spacer()
                    Button("Check") { checkChatGPT() }
                }
                .onAppear { checkChatGPT() }
                TextField("Model (leave empty for your plan's default)", text: $settings.chatgptModel)
                Text("Runs on your ChatGPT plan through OpenAI's Codex tool: no API key and nothing billed beyond the plan. Set up once in Terminal: 1) brew install --cask codex (or: npm install -g @openai/codex), 2) codex login, then sign in with your ChatGPT account in the browser. It answers what you say or type, sees the screen when a question needs it, writes into text fields and powers prompt polish. Answers arrive whole, so the voice starts a moment later than on Claude. Background agents and the long-term memory keeper still need Claude Code.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if settings.brain == .gemini {
                keyRow(.gemini, title: "Gemini API key", draft: $geminiDraft.value,
                       link: "https://aistudio.google.com/apikey", hint: "Free: create a key in Google AI Studio (no billing needed).")
                Picker("Gemini model", selection: $settings.geminiModel) {
                    ForEach(["gemini-3.8-flash", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite"], id: \.self) { Text($0).tag($0) }
                }
                Toggle("Answer with fast free providers first (Groq, then Mistral and OpenRouter if added)", isOn: $settings.groqFirst)
                if settings.groqFirst {
                    Text("Each turn goes to the first provider with room left this minute, then Gemini. Groq's free tier fits about one screenshot question a minute. Screenshots for those turns go to that provider instead of Google. Free only while those accounts have no billing set up.")
                        .font(.caption).foregroundStyle(.secondary)
                    keyRow(.mistral, title: "Mistral API key (optional)", draft: $mistralDraft.value, link: "https://console.mistral.ai/api-keys",
                           hint: "Free plan: check it says free in Mistral's console before adding. Never add a card.")
                    keyRow(.openrouter, title: "OpenRouter API key (optional)", draft: $openRouterDraft.value, link: "https://openrouter.ai/settings/keys",
                           hint: "Free models only (50 requests a day). Sidekick refuses models that aren't “:free”.")
                    TextField("OpenRouter free model", text: $settings.openRouterModel).font(.caption)
                }
                Toggle("Send a screenshot each time I talk (lets it see icons, like Clicky)", isOn: $settings.sendScreenshots)
                if settings.sendScreenshots {
                    Toggle("Skip the screenshot for questions that aren't about the screen", isOn: $settings.smartScreenshots)
                }
                Text("Free tier: Google may use free-tier requests to improve its models, and there's a daily limit. When it's reached or you're offline, Sidekick answers with your local model instead. Never enable billing on this key unless you want paid usage.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Dictation", selection: $settings.dictation) {
                ForEach(DictationEngine.allCases) { Text($0.label).tag($0) }
            }
            if settings.dictation == .groq {
                keyRow(.groq, title: "Groq API key", draft: $groqDraft.value,
                       link: "https://console.groq.com/keys", hint: "Free: about 2,000 transcriptions a day. Audio is sent to Groq only when you release the talk key.")
            }
        }
        .id(refresh.value)
    }

    @ViewBuilder
    private func keyRow(_ key: KeychainStore.Key, title: String, draft: Binding<String>, link: String, hint: String) -> some View {
        let saved = KeychainStore.has(key)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                if saved {
                    Label("Saved in Keychain", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
                }
            }
            HStack {
                SecureField(saved ? "Paste a new key to replace it" : "Paste key", text: draft)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    KeychainStore.set(key, draft.wrappedValue)
                    draft.wrappedValue = ""
                    refresh.value += 1
                }
                .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
                if saved {
                    Button("Test") { test(key) }
                    Button("Remove") { KeychainStore.set(key, nil); refresh.value += 1 }
                }
            }
            .controlSize(.small)
            HStack(spacing: 4) {
                Text(hint).font(.caption).foregroundStyle(.secondary)
                Link("Get a key", destination: URL(string: link)!).font(.caption)
            }
            if let s = status.value[key.rawValue] { Text(s).font(.caption).foregroundStyle(s.hasPrefix("✓") ? .green : .orange) }
        }
    }

    private func test(_ key: KeychainStore.Key) {
        status.value[key.rawValue] = "Testing…"
        Task {
            let result: String
            switch key {
            case .gemini:
                do {
                    var text = ""
                    for try await e in GeminiClient(apiKey: KeychainStore.get(.gemini) ?? "", model: settings.geminiModel)
                        .stream(system: nil, contents: [["role": "user", "parts": [["text": "Reply with just: ok"]]]], thinkingLevel: nil) {
                        if case .text(let t) = e { text += t }
                    }
                    result = "✓ Gemini answered: \(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))"
                } catch { result = "✗ \(error.localizedDescription)" }
            case .groq:
                // One second of silence is a valid upload; it proves the key works without recording anything.
                let rec = SpeechRecorder()
                let silence = AVAudioPCMBuffer.silence(seconds: 1)
                rec.append(silence)
                do {
                    _ = try await GroqTranscriber(apiKey: KeychainStore.get(.groq) ?? "").transcribe(wav: rec.wav())
                    result = "✓ Groq Whisper is working."
                } catch { result = "✗ \(error.localizedDescription)" }
            case .mistral, .openrouter:
                let provider: ChatProvider = key == .mistral ? .mistral() : .openRouter(model: settings.openRouterModel)
                do {
                    var text = ""
                    for try await t in OpenAIChatClient(apiKey: KeychainStore.get(key) ?? "", provider: provider)
                        .stream(system: "Reply with just: ok", messages: [.user("ok?")]) { text += t }
                    result = "✓ \(provider.name) answered: \(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))"
                } catch { result = "✗ \(error.localizedDescription)" }
            }
            status.value[key.rawValue] = result
        }
    }
}

import AVFoundation
extension AVAudioPCMBuffer {
    static func silence(seconds: Double) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(16000 * seconds))!
        buf.frameLength = buf.frameCapacity
        return buf
    }
}

/// Settings › Voice & memory: training, vocabulary, and what Sidekick remembers about you.
struct VoiceMemorySection: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var app: AppDelegate
    @StateObject private var newWord = Local("")
    @StateObject private var facts = Local<[MemoryStore.Fact]>([])
    @StateObject private var showTraining = Local(false)

    var body: some View {
        Section("Voice training") {
            DisclosureGroup("Read a few passages so dictation understands you better", isExpanded: $showTraining.value) {
                VoiceTrainingView(training: app.training).padding(.top, 4)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("My words (names, apps, jargon it should spell right)")
                HStack {
                    TextField("Add a word", text: $newWord.value).textFieldStyle(.roundedBorder).onSubmit(addWord)
                    Button("Add", action: addWord).controlSize(.small)
                }
                if !settings.vocabulary.isEmpty {
                    Text(settings.vocabulary.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    Button("Clear words") { settings.vocabulary = [] }.controlSize(.small)
                }
            }
        }
        Section("Memory") {
            if facts.value.isEmpty {
                Text("Nothing yet. Say \"remember that I…\" or Sidekick saves lasting preferences on its own.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(facts.value) { f in
                HStack {
                    Text(f.text).font(.callout)
                    Spacer()
                    Button { MemoryStore().forget(f.id); load() } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).help("Forget this")
                }
            }
            Text("Stored only on this Mac (~/Library/Application Support/Sidekick/memory.json).").font(.caption2).foregroundStyle(.tertiary)
        }
        .onAppear(perform: load)
    }

    private func load() { facts.value = MemoryStore().all().reversed() }

    private func addWord() {
        let w = newWord.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return }
        if !settings.vocabulary.contains(w) { settings.vocabulary.append(w) }
        newWord.value = ""
    }
}

/// Open at login, via launchd: macOS then treats Sidekick as its own app for privacy permissions
/// (when another app launches it, macOS may check that app's permissions instead).
struct LaunchAtLoginToggle: View {
    @StateObject private var on = Local(SMAppService.mainApp.status == .enabled)
    @StateObject private var error = Local<String?>(nil)
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Open Sidekick when I log in", isOn: Binding(get: { on.value }, set: { newValue in
                do {
                    if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    on.value = SMAppService.mainApp.status == .enabled
                    error.value = nil
                } catch { self.error.value = error.localizedDescription }
            }))
            if let e = error.value { Text(e).font(.caption).foregroundStyle(.red) }
        }
    }
}
