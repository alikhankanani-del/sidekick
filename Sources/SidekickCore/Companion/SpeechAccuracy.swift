import Foundation

/// Scores a transcript against the text the user read aloud (voice training).
public enum SpeechAccuracy {
    public struct Score: Equatable, Sendable {
        /// Word error rate: (substitutions + deletions + insertions) / reference words. 0 is perfect.
        public let wordErrorRate: Double
        /// Reference words the transcript got wrong or dropped, in reading order (candidates for the vocabulary).
        public let missed: [String]
        public var accuracy: Double { max(0, 1 - wordErrorRate) }
    }

    static func words(_ s: String) -> [String] {
        s.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
    }

    public static func score(reference: String, transcript: String) -> Score {
        let originals = reference.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'’")).inverted).filter { !$0.isEmpty }
        let r = words(reference), h = words(transcript)
        guard !r.isEmpty else { return Score(wordErrorRate: h.isEmpty ? 0 : 1, missed: []) }
        // Levenshtein over words, keeping the path to find which reference words were missed.
        var d = Array(repeating: Array(repeating: 0, count: h.count + 1), count: r.count + 1)
        for i in 0...r.count { d[i][0] = i }
        for j in 0...h.count { d[0][j] = j }
        if !r.isEmpty && !h.isEmpty {
            for i in 1...r.count {
                for j in 1...h.count {
                    d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (r[i - 1] == h[j - 1] ? 0 : 1))
                }
            }
        }
        var missed: [String] = []
        var i = r.count, j = h.count
        while i > 0 {
            if j > 0, d[i][j] == d[i - 1][j - 1] + (r[i - 1] == h[j - 1] ? 0 : 1) {
                if r[i - 1] != h[j - 1] { missed.append(originals.indices.contains(i - 1) ? originals[i - 1] : r[i - 1]) }
                i -= 1; j -= 1
            } else if d[i][j] == d[i - 1][j] + 1 {
                missed.append(originals.indices.contains(i - 1) ? originals[i - 1] : r[i - 1])
                i -= 1
            } else {
                j -= 1
            }
        }
        return Score(wordErrorRate: Double(d[r.count][h.count]) / Double(r.count), missed: missed.reversed())
    }

    /// Passages for voice training: everyday requests mixed with app names, people and numbers.
    public static let passages = [
        "Hey Sidekick, open Safari and search for the best way to learn Swift, then save a note about it.",
        "Could you show me where the export button is in Final Cut Pro? I want to share this video on WhatsApp.",
        "Remind me to call Priya at five thirty tomorrow, and draft an email to the design team about the new logo.",
        "I mostly use Figma, Visual Studio Code and Google Chrome, and I work on Python and JavaScript projects.",
    ]
}
