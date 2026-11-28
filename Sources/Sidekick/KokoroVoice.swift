import Foundation

/// Kokoro, a free open-source neural voice, running on this Mac in a small Python helper
/// (`kokoro_server.py`, installed under ~/Library/Application Support/Sidekick/kokoro).
/// The helper keeps the model loaded and turns each sentence into a WAV file; no network is used.
@MainActor
final class KokoroVoice {
    static let shared = KokoroVoice()

    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Sidekick/kokoro", isDirectory: true)
    private static var python: URL { directory.appendingPathComponent("venv/bin/python") }
    private static var model: URL { directory.appendingPathComponent("kokoro-v1.0.fp16.onnx") }

    /// Good-sounding English voices (American "a…", British "b…"; f = female, m = male).
    static let recommendedVoices: [(id: String, name: String)] = [
        ("af_heart", "Heart (US, warm)"), ("af_bella", "Bella (US)"), ("af_nicole", "Nicole (US, soft)"),
        ("am_michael", "Michael (US)"), ("am_fenrir", "Fenrir (US, deep)"), ("am_puck", "Puck (US, upbeat)"),
        ("bf_emma", "Emma (UK)"), ("bf_isabella", "Isabella (UK)"), ("bm_george", "George (UK)"), ("bm_fable", "Fable (UK)"),
    ]

    var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: Self.python.path) && FileManager.default.fileExists(atPath: Self.model.path)
            && Bundle.main.url(forResource: "kokoro_server", withExtension: "py") != nil
    }

    private(set) var isReady = false
    private(set) var failed = false
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<URL?, Never>] = [:]
    private var readyWaiters: [CheckedContinuation<Bool, Never>] = []

    /// Starts the helper (≈2.5 s to load the model). Safe to call repeatedly.
    func start() {
        guard process == nil, isInstalled, !failed, let script = Bundle.main.url(forResource: "kokoro_server", withExtension: "py") else { return }
        let p = Process()
        p.executableURL = Self.python
        p.arguments = ["-I", script.path, Self.directory.path]
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            Task { @MainActor in self?.received(data) }
        }
        p.terminationHandler = { [weak self] _ in Task { @MainActor in self?.terminated() } }
        do { try p.run() } catch { failed = true; return }
        process = p
        input = stdin.fileHandleForWriting
    }

    private func received(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if obj["ready"] as? Bool == true {
                isReady = true
                readyWaiters.forEach { $0.resume(returning: true) }
                readyWaiters.removeAll()
            } else if let id = obj["id"] as? Int, let c = pending.removeValue(forKey: id) {
                c.resume(returning: (obj["path"] as? String).map { URL(fileURLWithPath: $0) })
            }
        }
    }

    private func terminated() {
        process = nil
        input = nil
        if !isReady { failed = true }
        isReady = false
        pending.values.forEach { $0.resume(returning: nil) }
        pending.removeAll()
        readyWaiters.forEach { $0.resume(returning: false) }
        readyWaiters.removeAll()
    }

    private func waitUntilReady() async -> Bool {
        if isReady { return true }
        start()
        guard process != nil else { return false }
        return await withCheckedContinuation { readyWaiters.append($0) }
    }

    /// Renders one sentence. Returns nil if the voice isn't available (callers fall back to Apple's voice).
    func synthesize(_ text: String, voice: String, speed: Float) async -> URL? {
        guard await waitUntilReady(), let input else { return nil }
        nextID += 1
        let id = nextID
        let req: [String: Any] = ["id": id, "text": text, "voice": voice, "speed": Double(min(max(speed, 0.6), 1.6))]
        guard var line = try? JSONSerialization.data(withJSONObject: req) else { return nil }
        line.append(0x0A)
        return await withCheckedContinuation { c in
            pending[id] = c
            input.write(line)
        }
    }

    func stop() {
        process?.terminate()
    }
}
