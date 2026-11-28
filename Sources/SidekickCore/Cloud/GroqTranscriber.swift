import AVFoundation
import Foundation

/// Speech-to-text with Whisper large-v3-turbo on Groq's free tier (much better with accents than
/// Apple's on-device model). Audio is uploaded only when the user releases push-to-talk.
public struct GroqTranscriber: Sendable {
    public let apiKey: String
    public var model = "whisper-large-v3-turbo"

    public init(apiKey: String) { self.apiKey = apiKey }

    /// `vocabulary` (names, apps, jargon) is passed as Whisper's prompt, which biases it toward those spellings.
    /// `context` (recent conversation) and `vocabulary` go into Whisper's prompt, which biases it toward those words.
    public func transcribe(wav: Data, language: String? = "en", vocabulary: [String] = [], context: String? = nil) async throws -> String {
        guard !apiKey.isEmpty else { throw CloudError.missingKey("Groq") }
        let boundary = "sidekick-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("model", model)
        field("response_format", "json")
        field("temperature", "0")
        if let language { field("language", language) }
        let prompt = [context, vocabulary.isEmpty ? nil : vocabulary.prefix(60).joined(separator: ", ")].compactMap { $0 }.joined(separator: " ")
        if !prompt.isEmpty { field("prompt", String(prompt.prefix(600))) }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw CloudError.network(e.localizedDescription)
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(decoding: data, as: UTF8.self)
        switch status {
        case 200:
            struct R: Decodable { let text: String }
            return try JSONDecoder().decode(R.self, from: data).text.trimmingCharacters(in: .whitespacesAndNewlines)
        case 401, 403: throw CloudError.badKey("Groq")
        case 429: throw CloudError.rateLimited("Groq")
        default: throw CloudError.http(status, String(text.prefix(300)))
        }
    }
}

/// Accumulates microphone buffers and encodes them as 16 kHz mono 16-bit WAV (what Whisper expects).
public final class SpeechRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Int16] = []
    private var converter: AVAudioConverter?
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    /// Cap at ~2 minutes so a stuck key can't grow memory without bound.
    private let maxSamples = 16000 * 120

    public init() {}

    public func reset() {
        lock.lock(); samples.removeAll(keepingCapacity: true); converter = nil; lock.unlock()
    }

    public func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard samples.count < maxSamples else { return }
        if converter == nil || converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: target) }
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        if error == nil, let ch = out.int16ChannelData?[0] {
            samples.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(out.frameLength)))
        }
    }

    public var duration: Double {
        lock.lock(); defer { lock.unlock() }
        return Double(samples.count) / 16000
    }

    public func wav() -> Data {
        lock.lock(); let pcm = samples; lock.unlock()
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let byteCount = UInt32(pcm.count * 2)
        d.append("RIFF".data(using: .ascii)!); u32(36 + byteCount); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(byteCount)
        pcm.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
        return d
    }
}
