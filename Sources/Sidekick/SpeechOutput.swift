import AVFoundation

/// Spoken replies: the Kokoro neural voice when installed, Apple's built-in voices otherwise (both on-device, free).
/// Sentences can be queued while the model is still writing, so speech starts after the first sentence.
@MainActor
final class SpeechOutput: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    @Published private(set) var isSpeaking = false
    /// Called with the character offset (across all queued sentences) just past each word as it's spoken.
    var onProgress: ((Int) -> Void)?

    private let synth = AVSpeechSynthesizer()
    private var pending: [ObjectIdentifier: (base: Int, onStart: (() -> Void)?)] = [:]
    private var queuedChars = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var voiceIdentifier: String?
    var rate: Float = 0.52
    /// Kokoro settings. `useKokoro` falls back to Apple automatically if the helper isn't available.
    var useKokoro = true
    var kokoroVoice = "af_heart"
    var kokoroSpeed: Float = 1.05

    // Kokoro playback queue: sentences render in order while earlier ones play.
    private struct Clip { let base: Int; let text: String; let onStart: (() -> Void)?; let audio: Task<URL?, Never> }
    private var clips: [Clip] = []
    private var player: AVAudioPlayer?
    private var playing: Clip?
    private var progressTimer: Timer?
    private var generation = 0
    private var advancing = false

    private var kokoroUsable: Bool { useKokoro && KokoroVoice.shared.isInstalled && !KokoroVoice.shared.failed }

    /// Loads the neural voice in the background so the first reply doesn't wait for it.
    func prepare() { if kokoroUsable { KokoroVoice.shared.start() } }

    override init() {
        super.init()
        synth.delegate = self
    }

    /// Natural Siri/premium voices first, novelty voices never; prefers the user's language and region.
    static func availableVoices() -> [AVSpeechSynthesisVoice] {
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        let region = Locale.current.region?.identifier
        let novelty = ["Albert", "Bad News", "Bahh", "Bells", "Boing", "Bubbles", "Cellos", "Good News", "Jester", "Organ",
                       "Superstar", "Trinoids", "Whisper", "Wobble", "Zarvox", "Fred", "Junior", "Ralph", "Kathy"]
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(lang) && !novelty.contains($0.name) && !$0.identifier.contains("eloquence") }
            .sorted { a, b in
                if a.quality != b.quality { return a.quality.rawValue > b.quality.rawValue }
                let ar = region.map { a.language.hasSuffix($0) } ?? false, br = region.map { b.language.hasSuffix($0) } ?? false
                if ar != br { return ar }
                return a.name < b.name
            }
    }

    /// Starts a new reply: clears anything queued and resets caption offsets.
    func begin() {
        stop()
        queuedChars = 0
    }

    /// Queues one sentence. `onStart` runs when that sentence actually starts playing (used for pointing).
    /// Returns the character offset where this sentence starts in the caption.
    @discardableResult
    func enqueue(_ text: String, onStart: (() -> Void)? = nil) -> Int {
        let base = queuedChars
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { onStart?(); return base }
        if kokoroUsable {
            queuedChars += clean.count + 1
            isSpeaking = true
            let voice = kokoroVoice, speed = kokoroSpeed
            // Long sentences are split at natural pauses so the first short piece plays almost at once
            // while the rest renders behind it (Kokoro renders a whole piece before it can play).
            var offset = base
            for (i, piece) in Self.speechChunks(clean, firstChunk: clips.isEmpty && player == nil).enumerated() {
                let audio = Task { await KokoroVoice.shared.synthesize(piece, voice: voice, speed: speed) }
                clips.append(Clip(base: offset, text: piece, onStart: i == 0 ? onStart : nil, audio: audio))
                offset += piece.count + 1
            }
            advance()
            return base
        }
        let u = AVSpeechUtterance(string: clean)
        u.voice = voiceIdentifier.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? Self.availableVoices().first
        u.rate = rate
        u.postUtteranceDelay = 0.02
        pending[ObjectIdentifier(u)] = (base, onStart)
        queuedChars += clean.count + 1
        isSpeaking = true
        synth.speak(u)
        return base
    }

    /// Waits until everything queued has been spoken (or speech was stopped).
    func finish() async {
        guard isSpeaking else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func speak(_ text: String) async {
        begin()
        enqueue(text)
        await finish()
    }

    func stop() {
        if synth.isSpeaking || synth.isPaused { synth.stopSpeaking(at: .immediate) }
        pending.removeAll()
        generation += 1
        clips.forEach { $0.audio.cancel() }
        clips.removeAll()
        player?.stop()
        player = nil
        playing = nil
        advancing = false
        progressTimer?.invalidate()
        progressTimer = nil
        done()
    }

    /// Splits at commas, semicolons, dashes or conjunctions into pieces of roughly 25–90 characters.
    /// The very first piece of a reply is kept short, because it decides how soon the voice starts.
    static func speechChunks(_ text: String, firstChunk: Bool) -> [String] {
        // Only the reply's first sentence is split (once), to start the voice sooner. Splitting later sentences
        // made audible pauses mid-sentence; they render while earlier audio plays anyway.
        guard firstChunk, text.count > 60 else { return [text] }
        let limit = 35
        var pieces: [String] = []
        var current = ""
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let joiners: Set<String> = ["and", "but", "while", "so", "because", "which", "then", "or"]
        for (i, word) in words.enumerated() {
            let next = i + 1 < words.count ? words[i + 1].lowercased() : ""
            current += (current.isEmpty ? "" : " ") + word
            let pauseHere = word.hasSuffix(",") || word.hasSuffix(";") || word.hasSuffix(":") || word == "—" || word == "–"
                || joiners.contains(next.trimmingCharacters(in: .punctuationCharacters))
            // One split only: at the first natural pause after ~25 characters (or a hard cap).
            if pieces.isEmpty, (pauseHere && current.count >= 25) || current.count >= limit + 25 {
                pieces.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            // Don't leave a tiny tail on its own: it sounds clipped.
            if current.count < 15, let last = pieces.popLast() { pieces.append(last + " " + current) } else { pieces.append(current) }
        }
        return pieces
    }

    /// Plays the next rendered clip once the current one ends.
    private func advance() {
        guard player == nil, !advancing, !clips.isEmpty else { return }
        advancing = true
        let clip = clips.removeFirst()
        let gen = generation
        Task { @MainActor in
            let url = await clip.audio.value
            guard gen == self.generation else { return }
            self.advancing = false
            self.playing = clip
            self.onProgress?(clip.base)
            clip.onStart?()
            if let url, let p = try? AVAudioPlayer(contentsOf: url) {
                p.delegate = self
                self.player = p
                p.play()
                // Kokoro has no word timing: move the caption through the sentence in step with playback.
                self.progressTimer?.invalidate()
                self.progressTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let p = self.player, let c = self.playing, p.duration > 0 else { return }
                        self.onProgress?(c.base + Int(Double(c.text.count) * min(p.currentTime / p.duration, 1)))
                    }
                }
            } else {
                // Voice helper unavailable: say this sentence with Apple's voice instead, then carry on.
                self.useKokoro = false
                self.enqueueAppleAfterKokoro(clip)
            }
        }
    }

    /// Moves this clip and everything still queued over to Apple's voice (keeping caption offsets and pointing).
    private func enqueueAppleAfterKokoro(_ first: Clip) {
        let rest = clips
        clips.removeAll()
        playing = nil
        for clip in [first] + rest {
            clip.audio.cancel()
            let u = AVSpeechUtterance(string: clip.text)
            u.voice = voiceIdentifier.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? Self.availableVoices().first
            u.rate = rate
            // The first clip's onStart already ran; the rest run when Apple starts each sentence.
            pending[ObjectIdentifier(u)] = (clip.base, clip.base == first.base ? nil : clip.onStart)
            synth.speak(u)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard p === self.player else { return }
            if let c = self.playing { self.onProgress?(c.base + c.text.count) }
            self.player = nil
            self.playing = nil
            self.progressTimer?.invalidate()
            self.progressTimer = nil
            if self.clips.isEmpty && !self.advancing && self.pending.isEmpty { self.done() } else { self.advance() }
        }
    }

    private func done() {
        isSpeaking = false
        let w = waiters
        waiters.removeAll()
        w.forEach { $0.resume() }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            if let entry = self.pending[id] {
                self.onProgress?(entry.base)
                entry.onStart?()
            }
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        let end = range.location + range.length
        Task { @MainActor in
            if let entry = self.pending[id] { self.onProgress?(entry.base + end) }
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            if let entry = self.pending.removeValue(forKey: id) { self.onProgress?(entry.base + utterance.speechString.count) }
            // Don't check `s.isSpeaking`: it is still true inside this callback for the last sentence.
            if self.pending.isEmpty && self.clips.isEmpty && self.player == nil && !self.advancing { self.done() }
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in
            self.pending.removeValue(forKey: id)
            if self.pending.isEmpty { self.done() }
        }
    }
}
