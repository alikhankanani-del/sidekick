import AVFoundation
import SidekickCore
import Speech

/// Push-to-talk dictation using Apple's on-device speech recognizer.
/// Audio never leaves the Mac: if on-device recognition isn't available, it refuses rather than using Apple's servers.
@MainActor
final class VoiceInput: ObservableObject {
    @Published var isListening = false
    @Published var transcript = ""
    @Published var error: String?
    /// Microphone loudness (RMS, ~0…0.3) for the waveform. Updated ~20×/s while listening.
    @Published var level: Float = 0

    /// Delivered when the user stops talking (or presses the mic button again).
    var onFinished: ((String) -> Void)?

    private let engine = AVAudioEngine()
    /// Every call into the audio engine happens here, in order, off the main thread.
    private let audioQueue = DispatchQueue(label: "sidekick.voice.engine", qos: .userInteractive)
    private var startToken = 0
    private var micStarted = false
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    /// Push-to-talk: no silence auto-stop; the key release ends the recording.
    private var pushToTalk = false
    private var finalWaiter: CheckedContinuation<Void, Never>?
    private var levelTick = 0
    /// Raw audio of the current recording (16 kHz WAV for Whisper), kept alongside Apple's live transcript.
    let recorder = SpeechRecorder()
    private(set) var lastRecording: Data?
    /// Words to bias recognition toward (names, apps, jargon).
    var vocabulary: [String] = []
    /// When Whisper does the real transcription, Apple's recognizer is only for live captions and may be missing.
    var appleRecognizerOptional = false
    /// Apple's voice processing (noise suppression); set from Settings, and turned off if the mic doesn't support it.
    var useVoiceProcessing = false

    func toggle() { isListening ? stop(deliver: true) : start() }

    func beginPushToTalk() {
        pushToTalk = true
        start()
    }

    /// Ends a push-to-talk recording and returns the transcript, waiting briefly for the final result.
    func endPushToTalk() async -> String {
        guard isListening else {
            pushToTalk = false
            return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        haltEngine()
        request?.endAudio()
        level = 0
        lastRecording = recorder.duration > 0.25 ? recorder.wav() : nil
        // On-device recognition usually finalizes within a few hundred ms of endAudio.
        if recognition != nil { await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in await withCheckedContinuation { self.finalWaiter = $0 } }
            group.addTask { try? await Task.sleep(nanoseconds: 1_200_000_000) }
            await group.next()
            group.cancelAll()
        } }
        finalWaiter?.resume()
        finalWaiter = nil
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        stop(deliver: false)
        pushToTalk = false
        return text
    }

    func start() {
        error = nil
        let startedForPushToTalk = pushToTalk
        Task {
            let allowed = await Self.authorize()
            // The key may have been released while macOS was checking permissions.
            if startedForPushToTalk && !pushToTalk { return }
            guard allowed else {
                error = "Sidekick needs Microphone and Speech Recognition access. Allow it in System Settings › Privacy & Security."
                return
            }
            do { try begin() } catch {
                self.error = error.localizedDescription
                stop(deliver: false)
            }
        }
    }

    static func authorize() async -> Bool {
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    private func begin() throws {
        let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        let appleReady = recognizer.map { $0.isAvailable && $0.supportsOnDeviceRecognition } ?? false
        if !appleReady && !appleRecognizerOptional {
            throw VoiceError("On-device speech recognition isn't installed for \(recognizer?.locale.identifier ?? "your language"). Turn on Dictation in System Settings › Keyboard to download it.")
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        req.contextualStrings = Array(vocabulary.prefix(100))
        request = req
        recorder.reset()
        lastRecording = nil
        let recorder = self.recorder

        // Starting the microphone waits on macOS's audio system, which can take seconds when it's busy or stuck. That
        // wait must never happen on the main thread: it would freeze the Dock, the companion and every key press.
        let engine = self.engine
        let voiceProcessing = useVoiceProcessing
        startToken += 1
        let token = startToken
        audioQueue.async { [weak self] in
            let input = engine.inputNode
            // Apple's voice processing: noise suppression, echo cancellation and level control, which gives Whisper
            // cleaner audio. Other apps' sound is barely ducked. If a device doesn't support it, record without.
            if !voiceProcessing, input.isVoiceProcessingEnabled { try? input.setVoiceProcessingEnabled(false) }
            if voiceProcessing, !input.isVoiceProcessingEnabled, (try? input.setVoiceProcessingEnabled(true)) != nil {
                input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                    enableAdvancedDucking: false, duckingLevel: .min)
            }
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                req.append(buffer)
                recorder.append(buffer)
                guard let data = buffer.floatChannelData?[0] else { return }
                let n = Int(buffer.frameLength)
                var sum: Float = 0
                for i in stride(from: 0, to: n, by: 4) { sum += data[i] * data[i] }
                let rms = (sum / Float(max(n / 4, 1))).squareRoot()
                Task { @MainActor in
                    guard let self else { return }
                    self.levelTick += 1
                    if self.levelTick % 2 == 0 { self.level = rms }
                }
            }
            engine.prepare()
            var failure: String?
            do { try engine.start() } catch { failure = error.localizedDescription }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.startToken == token else { return }
                    self.micStarted = failure == nil
                    if let failure, self.isListening { self.error = failure; self.stop(deliver: false) }
                }
            }
        }
        micStarted = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.startToken == token, self.isListening, !self.micStarted else { return }
                self.error = "The microphone isn't starting: macOS audio isn't responding. Restarting the Mac (or its audio) fixes it."
            }
        }
        transcript = ""
        isListening = true
        if !pushToTalk { armSilenceTimer(seconds: 6) }

        guard appleReady, let recognizer else { return }
        recognition = recognizer.recognitionTask(with: req) { [weak self] result, err in
            Task { @MainActor in
                guard let self, self.isListening else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal {
                        if self.pushToTalk { self.finalWaiter?.resume(); self.finalWaiter = nil; return }
                        self.stop(deliver: true); return
                    }
                    if !self.pushToTalk { self.armSilenceTimer(seconds: 1.8) }
                }
                if err != nil, result == nil {
                    if self.pushToTalk { self.finalWaiter?.resume(); self.finalWaiter = nil; return }
                    self.stop(deliver: true)
                }
            }
        }
    }

    /// Auto-stop after a pause, so the mic isn't left on.
    private func armSilenceTimer(seconds: TimeInterval) {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.stop(deliver: true) }
        }
    }

    private func haltEngine() {
        let engine = self.engine
        audioQueue.async {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
        }
    }

    func stop(deliver: Bool) {
        silenceTimer?.invalidate()
        silenceTimer = nil
        let wasListening = isListening
        isListening = false
        level = 0
        haltEngine()
        request?.endAudio()
        recognition?.cancel()
        request = nil
        recognition = nil
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if deliver, wasListening, !text.isEmpty { onFinished?(text) }
    }
}

struct VoiceError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
