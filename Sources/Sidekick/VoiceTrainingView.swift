import SidekickCore
import SwiftUI

/// Voice training: read a few passages aloud; each recording is transcribed by Apple and by Whisper and
/// scored against the real text. Sidekick then uses whichever engine understands you better and offers
/// to add the words it got wrong to your vocabulary (spelling hints for both engines).
@MainActor
final class VoiceTraining: ObservableObject {
    struct Result: Identifiable {
        let id = UUID()
        let passage: Int
        let apple: SpeechAccuracy.Score
        let whisper: SpeechAccuracy.Score?
        let whisperText: String?
        let appleText: String
    }

    @Published var index = 0
    @Published var recording = false
    @Published var working = false
    @Published var results: [Result] = []
    @Published var error: String?
    @Published var suggestions: [String] = []

    let voice: VoiceInput
    let settings: AppSettings
    init(voice: VoiceInput, settings: AppSettings) {
        self.voice = voice
        self.settings = settings
    }

    var passage: String { SpeechAccuracy.passages[min(index, SpeechAccuracy.passages.count - 1)] }
    var finished: Bool { results.count >= SpeechAccuracy.passages.count }

    func start() {
        error = nil
        voice.vocabulary = settings.vocabulary
        // Record even if Apple's on-device model is missing, so Whisper can still be scored.
        voice.appleRecognizerOptional = KeychainStore.has(.groq)
        voice.beginPushToTalk()
        recording = true
    }

    func stop() {
        recording = false
        working = true
        Task {
            let apple = await voice.endPushToTalk()
            let wav = voice.lastRecording
            var whisperText: String?
            if let key = KeychainStore.get(.groq), let wav {
                do { whisperText = try await GroqTranscriber(apiKey: key).transcribe(wav: wav, vocabulary: settings.vocabulary) } catch {
                    self.error = "Whisper: \(error.localizedDescription)"
                }
            }
            guard wav != nil || !apple.isEmpty else {
                working = false
                error = voice.error ?? "Nothing was recorded. Check microphone access."
                return
            }
            let ref = passage
            results.append(Result(passage: index, apple: SpeechAccuracy.score(reference: ref, transcript: apple),
                                  whisper: whisperText.map { SpeechAccuracy.score(reference: ref, transcript: $0) },
                                  whisperText: whisperText, appleText: apple))
            index += 1
            working = false
            if finished { conclude() }
        }
    }

    var appleAverage: Double { results.map(\.apple.accuracy).reduce(0, +) / Double(max(results.count, 1)) }
    var whisperAverage: Double? {
        let w = results.compactMap(\.whisper?.accuracy)
        return w.isEmpty ? nil : w.reduce(0, +) / Double(w.count)
    }

    /// Pick the better engine and collect words worth teaching (missed by the chosen engine, not tiny words).
    private func conclude() {
        let useWhisper = (whisperAverage ?? -1) >= appleAverage
        settings.dictation = useWhisper ? .groq : .apple
        let missed = results.flatMap { useWhisper ? ($0.whisper?.missed ?? []) : $0.apple.missed }
        var seen = Set(settings.vocabulary.map { $0.lowercased() })
        suggestions = missed.filter { word in
            let w = word.lowercased()
            guard w.count >= 3, !["the", "and", "for", "about", "then", "this", "could", "want"].contains(w), !seen.contains(w) else { return false }
            seen.insert(w)
            return true
        }
    }

    func addSuggestions(_ words: [String]) {
        settings.vocabulary = Array(Set(settings.vocabulary + words)).sorted()
        suggestions.removeAll { words.contains($0) }
    }

    func reset() {
        results = []
        index = 0
        suggestions = []
        error = nil
    }
}

struct VoiceTrainingView: View {
    @ObservedObject var training: VoiceTraining
    @StateObject private var picked = Local<Set<String>>([])

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !training.finished {
                Text("Passage \(training.index + 1) of \(SpeechAccuracy.passages.count). Read it out loud in your normal voice:")
                    .font(.caption).foregroundStyle(.secondary)
                Text(training.passage)
                    .font(.system(size: 14, weight: .medium))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    if training.recording {
                        Button { training.stop() } label: { Label("Done reading", systemImage: "stop.circle.fill") }
                            .buttonStyle(.borderedProminent).tint(.red)
                        Text("Recording…").font(.caption).foregroundStyle(.red)
                    } else if training.working {
                        ProgressView().controlSize(.small)
                        Text("Checking how well each engine heard you…").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button { training.start() } label: { Label("Start reading", systemImage: "mic.fill") }
                            .buttonStyle(.borderedProminent).tint(companionAccent)
                    }
                }
            }
            ForEach(training.results) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Passage \(r.passage + 1)").font(.caption.weight(.semibold))
                    Text("Apple: \(Int(r.apple.accuracy * 100))% — “\(r.appleText.isEmpty ? "(nothing)" : r.appleText)”").font(.caption2)
                    if let w = r.whisper {
                        Text("Whisper: \(Int(w.accuracy * 100))% — “\(r.whisperText ?? "")”").font(.caption2)
                    }
                }
                .foregroundStyle(.secondary)
            }
            if training.finished {
                let w = training.whisperAverage
                Text("Apple understood \(Int(training.appleAverage * 100))% of your words"
                     + (w.map { ", Whisper \(Int($0 * 100))%." } ?? ". Add a Groq key to compare with Whisper."))
                    .font(.callout.weight(.medium))
                Text("Sidekick now uses \(training.settings.dictation.label).").font(.caption).foregroundStyle(.secondary)
                if !training.suggestions.isEmpty {
                    Text("Words it got wrong. Add them as spelling hints?").font(.caption)
                    FlowChips(words: training.suggestions, picked: $picked.value)
                    Button("Add \(picked.value.isEmpty ? "all" : "selected")") {
                        training.addSuggestions(picked.value.isEmpty ? training.suggestions : Array(picked.value))
                        picked.value = []
                    }
                    .controlSize(.small)
                }
                Button("Train again") { training.reset() }.controlSize(.small)
            }
            if let e = training.error { Text(e).font(.caption).foregroundStyle(.red) }
            Text("Note: neither engine can be retrained on your voice. Training picks the engine that hears your accent best and teaches it the words you use.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

struct FlowChips: View {
    let words: [String]
    @Binding var picked: Set<String>
    var body: some View {
        // Simple wrapping row of toggleable chips.
        let rows = stride(from: 0, to: words.count, by: 4).map { Array(words[$0..<min($0 + 4, words.count)]) }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { w in
                        Button(w) { if picked.contains(w) { picked.remove(w) } else { picked.insert(w) } }
                            .buttonStyle(.bordered).controlSize(.small)
                            .tint(picked.contains(w) ? companionAccent : .secondary)
                    }
                }
            }
        }
    }
}
