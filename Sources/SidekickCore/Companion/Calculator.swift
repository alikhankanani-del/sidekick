import Foundation

/// The quick-tools calculator: a small scientific expression evaluator (no `eval`, no NSExpression quirks).
/// Supports + − × ÷ ^ %, parentheses, implicit multiplication ("2π", "3(4+1)"), factorial, constants
/// (π, e, ans) and functions: sin cos tan asin acos atan sinh cosh tanh sqrt cbrt ln log log2 abs exp
/// floor ceil round. Trig works in degrees or radians.
public struct Calculator {
    public enum Angle: String, Sendable { case degrees, radians }
    public var angle: Angle = .degrees
    public var ans: Double = 0

    public struct Failure: Error, Equatable, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public init(angle: Angle = .degrees) { self.angle = angle }

    public func evaluate(_ expression: String) throws -> Double {
        var p = Parser(chars: Array(Self.normalize(expression)), calc: self)
        let v = try p.expression()
        p.skipSpaces()
        guard p.i == p.chars.count else { throw Failure(message: "Unexpected “\(String(p.chars[p.i...]).prefix(8))”") }
        guard v.isFinite else { throw Failure(message: v.isNaN ? "Not a number" : "Too big") }
        return v
    }

    /// Up to 10 significant digits, no trailing zeros; tiny rounding noise (sin 180° = 1e-16) becomes 0.
    public static func format(_ v: Double) -> String {
        if abs(v) < 1e-12 { return "0" }
        if abs(v) >= 1e15 || abs(v) < 1e-6 { return String(format: "%.8g", v) }
        var s = String(format: "%.10g", v)
        if s.contains("."), !s.contains("e") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }

    static func normalize(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "√", with: "sqrt")
            .replacingOccurrences(of: "π", with: "pi").replacingOccurrences(of: "**", with: "^")
            .replacingOccurrences(of: ",", with: "")
    }

    struct Parser {
        let chars: [Character]
        let calc: Calculator
        var i = 0

        init(chars: [Character], calc: Calculator) { self.chars = chars; self.calc = calc }

        mutating func skipSpaces() { while i < chars.count, chars[i] == " " { i += 1 } }
        mutating func peek() -> Character? { skipSpaces(); return i < chars.count ? chars[i] : nil }
        mutating func eat(_ c: Character) -> Bool { if peek() == c { i += 1; return true }; return false }

        // expression := term (('+'|'-') term)*
        mutating func expression() throws -> Double {
            var v = try term()
            while true {
                if eat("+") { v += try term() } else if eat("-") { v -= try term() } else { return v }
            }
        }

        // term := unary (('*'|'/'|'%'|implicit) unary)*
        mutating func term() throws -> Double {
            var v = try unary()
            while true {
                if eat("*") { v *= try unary() }
                else if eat("/") {
                    let d = try unary()
                    guard d != 0 else { throw Failure(message: "Can't divide by zero") }
                    v /= d
                } else if eat("%") {
                    // "50%" alone is 0.5; "7 % 3" is the remainder.
                    if let c = peek(), c.isNumber || c == "(" || c.isLetter || c == "." { v = v.truncatingRemainder(dividingBy: try unary()) } else { v /= 100 }
                } else if let c = peek(), c == "(" || c.isLetter || ((c.isNumber || c == ".") && i > 0 && chars[i - 1] == ")") {
                    v *= try unary()   // implicit multiplication: 2π, 3(4+1), 2sin30
                } else { return v }
            }
        }

        // unary := ('-'|'+') unary | power
        mutating func unary() throws -> Double {
            if eat("-") { return -(try unary()) }
            if eat("+") { return try unary() }
            return try power()
        }

        // power := postfix ('^' unary)?   (right-associative, so 2^3^2 = 512 and 2^-1 = 0.5)
        mutating func power() throws -> Double {
            let base = try postfix()
            if eat("^") { return pow(base, try unary()) }
            return base
        }

        // postfix := primary '!'*
        mutating func postfix() throws -> Double {
            var v = try primary()
            while eat("!") {
                guard v >= 0, v == v.rounded(), v <= 170 else { throw Failure(message: "Factorial needs a whole number up to 170") }
                v = (1...max(Int(v), 1)).reduce(1.0) { $0 * Double($1) }
            }
            return v
        }

        mutating func primary() throws -> Double {
            guard let c = peek() else { throw Failure(message: "Incomplete expression") }
            if eat("(") {
                let v = try expression()
                _ = eat(")")   // a missing ")" at the end is forgiven, like most calculators
                return v
            }
            if c.isNumber || c == "." {
                var s = ""
                while i < chars.count, chars[i].isNumber || chars[i] == "." { s.append(chars[i]); i += 1 }
                if i < chars.count, chars[i] == "e", i + 1 < chars.count, chars[i + 1].isNumber || chars[i + 1] == "-" {
                    s.append("e"); i += 1
                    if chars[i] == "-" { s.append("-"); i += 1 }
                    while i < chars.count, chars[i].isNumber { s.append(chars[i]); i += 1 }
                }
                guard let v = Double(s) else { throw Failure(message: "Bad number “\(s)”") }
                return v
            }
            if c.isLetter {
                var name = ""
                // Letters, plus the digits of "log2" and "log10".
                while i < chars.count, chars[i].isLetter || (chars[i].isNumber && (name == "log" || name == "log1")) { name.append(chars[i]); i += 1 }
                switch name {
                case "pi": return .pi
                case "e": return M_E
                case "ans": return calc.ans
                default: break
                }
                let arg = try functionArgument()
                let toRad = calc.angle == .degrees ? Double.pi / 180 : 1
                switch name {
                case "sin": return sin(arg * toRad)
                case "cos": return cos(arg * toRad)
                case "tan":
                    let r = arg * toRad
                    guard abs(cos(r)) > 1e-12 else { throw Failure(message: "tan is undefined there") }
                    return tan(r)
                case "asin": return asin(arg) / toRad
                case "acos": return acos(arg) / toRad
                case "atan": return atan(arg) / toRad
                case "sinh": return sinh(arg)
                case "cosh": return cosh(arg)
                case "tanh": return tanh(arg)
                case "sqrt":
                    guard arg >= 0 else { throw Failure(message: "Square root of a negative number") }
                    return arg.squareRoot()
                case "cbrt": return cbrt(arg)
                case "ln":
                    guard arg > 0 else { throw Failure(message: "ln needs a positive number") }
                    return log(arg)
                case "log", "log10":
                    guard arg > 0 else { throw Failure(message: "log needs a positive number") }
                    return log10(arg)
                case "log2": return log2(arg)
                case "abs": return abs(arg)
                case "exp": return exp(arg)
                case "floor": return floor(arg)
                case "ceil": return ceil(arg)
                case "round": return arg.rounded()
                default: throw Failure(message: "Unknown function “\(name)”")
                }
            }
            throw Failure(message: "Unexpected “\(c)”")
        }

        /// "sin(30)", "sin 30" and "sin30" all work.
        mutating func functionArgument() throws -> Double {
            if peek() == "(" { return try primary() }
            return try power()
        }
    }
}
