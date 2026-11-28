import Foundation

/// How much a tool call can change things. Drives the approval policy in `Agent`.
public enum RiskLevel: String, Codable, Sendable, Comparable {
    /// Only observes (reads the screen, lists files). Never needs approval.
    case read
    /// Changes something small and easy to undo (opens an app, scrolls).
    case low
    /// Consequential: clicks, typing, writing/moving files, shell commands. Always needs approval.
    case high

    public static func < (a: RiskLevel, b: RiskLevel) -> Bool {
        let order: [RiskLevel] = [.read, .low, .high]
        return order.firstIndex(of: a)! < order.firstIndex(of: b)!
    }
}

public struct ToolError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Typed access to the model's arguments, tolerant of small-model quirks.
public struct ToolArgs: Sendable {
    public let raw: [String: JSONValue]
    public init(_ raw: [String: JSONValue]) { self.raw = raw }

    public func string(_ key: String) throws -> String {
        guard let s = raw[key]?.stringValue, !s.isEmpty else { throw ToolError("Missing required argument '\(key)'.") }
        return s
    }
    public func optionalString(_ key: String) -> String? {
        guard let s = raw[key]?.stringValue, !s.isEmpty else { return nil }
        return s
    }
    public func double(_ key: String) throws -> Double {
        guard let d = raw[key]?.doubleValue else { throw ToolError("Missing or non-numeric argument '\(key)'.") }
        return d
    }
    public func optionalDouble(_ key: String) -> Double? { raw[key]?.doubleValue }
    public func bool(_ key: String, default def: Bool) -> Bool { raw[key]?.boolValue ?? def }
    public func stringArray(_ key: String) -> [String] {
        if let a = raw[key]?.arrayValue { return a.compactMap(\.stringValue) }
        if let s = raw[key]?.stringValue { return s.split(separator: " ").map(String.init) }
        return []
    }
}

/// What the app provides to tools that touch the screen or the user's focus.
public protocol InteractionHost: Sendable {
    /// Called before synthetic clicks/keys: move the assistant out of the way and focus the target app.
    func prepareForInput() async
    func finishInput() async
    /// Toggle the visible "screen captured" indicator.
    func setCapturing(_ active: Bool) async
    /// The app the user was working in (never Sidekick itself).
    func targetAppPID() async -> pid_t?
    /// Lets the UI react when the agent opens/activates an app.
    func didActivate(pid: pid_t) async
}

public struct ToolContext: Sendable {
    public var sandbox: PathSandbox
    public var host: InteractionHost
    public init(sandbox: PathSandbox, host: InteractionHost) {
        self.sandbox = sandbox
        self.host = host
    }
}

public protocol Tool: Sendable {
    var name: String { get }
    var description: String { get }
    /// JSON schema of the arguments object.
    var parameters: JSONValue { get }
    /// True when the output contains text from the screen, a web page or a file.
    /// Such output is wrapped as untrusted and raises the approval bar for the rest of the task.
    var returnsUntrustedContent: Bool { get }
    func risk(for args: ToolArgs) -> RiskLevel
    /// One-line, human-readable description shown in approval prompts and the task log.
    func summary(for args: ToolArgs) -> String
    func run(_ args: ToolArgs, context: ToolContext) async throws -> String
}

public extension Tool {
    var returnsUntrustedContent: Bool { false }
    var schema: ToolSchema { ToolSchema(function: .init(name: name, description: description, parameters: parameters)) }
}

/// Builds a JSON schema object for tool parameters.
func params(_ props: [String: JSONValue] = [:], required: [String] = []) -> JSONValue {
    .object(["type": "object", "properties": .object(props), "required": .array(required.map { .string($0) })])
}

func prop(_ type: String, _ description: String, enumValues: [String]? = nil) -> JSONValue {
    var o: [String: JSONValue] = ["type": .string(type), "description": .string(description)]
    if let e = enumValues { o["enum"] = .array(e.map { .string($0) }) }
    if type == "array" { o["items"] = ["type": "string"] }
    return .object(o)
}

func truncate(_ s: String, _ limit: Int) -> String {
    guard s.count > limit else { return s }
    return String(s.prefix(limit)) + "\n…[truncated \(s.count - limit) characters]"
}

/// Quoted, shortened text for summaries.
func quoted(_ s: String, _ limit: Int = 60) -> String {
    let one = s.replacingOccurrences(of: "\n", with: "⏎")
    return "“" + (one.count > limit ? String(one.prefix(limit)) + "…" : one) + "”"
}
