import Foundation

/// Turns math written for screens (LaTeX like `$3x^5 - 2x^2$`, `\frac{a}{b}`, `f'(x)`) into words that read and
/// sound right: "3x to the fifth minus 2x squared", "a over b", "f prime of x". Without this, captions showed
/// `$` and `^` and the voice read them out.
public enum MathSpeech {
    static let ordinals = ["4": "fourth", "5": "fifth", "6": "sixth", "7": "seventh", "8": "eighth", "9": "ninth", "10": "tenth"]

    public static func clean(_ text: String) -> String {
        var s = text
        // Math segments first ($$…$$, $…$, \(…\), \[…\]), where operators are safe to turn into words.
        for pattern in [#"\$\$(.+?)\$\$"#, #"\$(.+?)\$"#, #"\\\((.+?)\\\)"#, #"\\\[(.+?)\\\]"#] {
            s = replace(s, pattern) { groups in words(groups[1], operators: true) }
        }
        // Math the model wrote without delimiters: only the unambiguous parts (powers, fractions, commands).
        s = words(s, operators: false)
        return s.replacingOccurrences(of: "$", with: "")
    }

    static func words(_ input: String, operators: Bool) -> String {
        var s = input
        // \frac{a}{b} → a over b (repeat for simple nesting)
        for _ in 0..<3 { s = replace(s, #"\\[dt]?frac\{([^{}]*)\}\{([^{}]*)\}"#) { "\($0[1]) over \($0[2])" } }
        s = replace(s, #"\\sqrt\{([^{}]*)\}"#) { "the square root of \($0[1])" }
        // derivatives: f''(x), f'(x)
        s = replace(s, #"([A-Za-z])''\(([^()]*)\)"#) { "\($0[1]) double prime of \($0[2])" }
        s = replace(s, #"([A-Za-z])'\(([^()]*)\)"#) { "\($0[1]) prime of \($0[2])" }
        // powers: x^2 squared, x^3 cubed, x^{5} to the fifth, x^n to the n
        s = replace(s, #"([A-Za-z0-9)\]])\s*\^\s*\{?\s*([0-9]+|[A-Za-z])\}?"#) { g in
            switch g[2] {
            case "2": return "\(g[1]) squared"
            case "3": return "\(g[1]) cubed"
            default:
                if let o = ordinals[g[2]] { return "\(g[1]) to the \(o)" }
                return "\(g[1]) to the power of \(g[2])"
            }
        }
        let commands: [(String, String)] = [
            (#"\\cdot"#, " times "), (#"\\times"#, " times "), (#"\\div"#, " divided by "), (#"\\pm"#, " plus or minus "),
            (#"\\leq?"#, " is at most "), (#"\\geq?"#, " is at least "), (#"\\neq"#, " is not equal to "),
            (#"\\approx"#, " is about "), (#"\\infty"#, "infinity"), (#"\\pi"#, "pi"), (#"\\theta"#, "theta"),
            (#"\\(left|right)"#, ""), (#"\\([A-Za-z]+)"#, "$1"),
        ]
        for (p, r) in commands { s = s.replacingOccurrences(of: p, with: r, options: .regularExpression) }
        s = s.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        if operators {
            s = replace(s, #"\b([A-Za-z])\(([A-Za-z0-9]+)\)"#) { "\($0[1]) of \($0[2])" }
            let ops: [(String, String)] = [(#"\s*=\s*"#, " equals "), (#"\s*\+\s*"#, " plus "), (#"\s+[-−]\s+"#, " minus "),
                                           (#"(?<=[0-9A-Za-z)])\s*[-−]\s*(?=[0-9A-Za-z(])"#, " minus "),
                                           (#"\s*\*\s*"#, " times "), (#"\s*/\s*"#, " over "), (#"\s*<\s*"#, " is less than "),
                                           (#"\s*>\s*"#, " is greater than ")]
            for (p, r) in ops { s = s.replacingOccurrences(of: p, with: r, options: .regularExpression) }
        }
        return s.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
    }

    /// Regex replace with a closure over capture groups (index 0 = whole match).
    static func replace(_ s: String, _ pattern: String, _ make: ([String]) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return s }
        var out = s
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            let groups = (0..<m.numberOfRanges).map { i -> String in
                guard let r = Range(m.range(at: i), in: s) else { return "" }
                return String(s[r])
            }
            if let r = Range(m.range, in: out) { out.replaceSubrange(r, with: make(groups)) }
        }
        return out
    }
}
