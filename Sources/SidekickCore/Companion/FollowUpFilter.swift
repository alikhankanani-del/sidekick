import Foundation

/// Decides whether a hands-free follow-up was real speech, and whether the user is wrapping up.
public enum FollowUpFilter {
    /// Whisper invents these from silence or background noise.
    static let hallucinations: Set<String> = [
        "", "you", "thank you", "thanks", "thank you for watching", "thanks for watching", "bye", "okay", "ok",
        "so", "um", "uh", "hmm", "mm", "the", "a", "i", "yeah",
    ]

    static func normalize(_ s: String) -> String {
        s.lowercased().components(separatedBy: CharacterSet.letters.union(.whitespaces).inverted).joined()
            .split(separator: " ").joined(separator: " ")
    }

    public static func isRealSpeech(_ whisper: String, appleHeard apple: String) -> Bool {
        let w = normalize(whisper)
        if w.isEmpty { return false }
        // Apple's live recognizer heard words too: trust it.
        if !normalize(apple).isEmpty { return true }
        // Otherwise only Whisper heard something; reject its usual silence phrases and tiny fragments.
        return !hallucinations.contains(w) && w.split(separator: " ").count >= 2
    }

    static let donePhrases = [
        "that's all", "thats all", "that is all", "no thanks", "no thank you", "i'm good", "im good", "i am good",
        "i'm done", "im done", "never mind", "nevermind", "stop", "stop listening", "no", "nope", "nothing",
        "that's it", "thats it", "all good", "i'm okay", "im okay", "no i'm okay", "no i think i'm okay", "goodbye", "bye",
        "thank you", "thanks", "ok thanks", "okay thanks", "got it thanks",
    ]

    /// Short replies that mean "we're done here".
    /// Phrases that end the conversation wherever they appear in a short reply ("I think we're good bro").
    static let doneAnywhere = [
        "we're good", "were good", "we are good", "i'm good", "im good", "all good", "all set", "i'm all set", "that's all",
        "thats all", "that's it", "thats it", "no thanks", "no thank you", "we're done", "were done", "i'm done", "im done",
        "that'll be all", "thatll be all", "nothing else", "i'm fine", "im fine", "see you", "see ya", "catch you later",
        "talk later", "never mind", "nevermind", "stop listening", "im okay", "im ok", "i am okay",
    ]

    public static func isDone(_ text: String) -> Bool {
        let t = normalize(text)
        guard t.split(separator: " ").count <= 7 else { return false }
        // One-word phrases ("no", "stop") only count on their own or nearly so: "no, I meant the other one" isn't goodbye.
        let words = t.split(separator: " ").count
        if donePhrases.contains(where: { t == $0 || (t.hasPrefix($0 + " ") && ($0.contains(" ") || words <= 3)) }) { return true }
        let padded = " " + t + " "
        return doneAnywhere.contains { padded.contains(" " + $0 + " ") }
    }
}
