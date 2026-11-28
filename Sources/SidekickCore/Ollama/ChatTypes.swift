import Foundation

public struct ChatMessage: Codable, Equatable, Sendable {
    public var role: String
    public var content: String
    public var thinking: String?
    public var toolCalls: [ToolCall]?
    public var toolName: String?
    /// JPEG screenshots attached to a user message (sent only to models that accept images; never saved).
    public var images: [Data] = []
    /// A cloud model's raw reply parts, echoed back verbatim on the next turn (Gemini needs its thought
    /// signatures returned with function calls). Never saved.
    public var providerParts: JSONValue?

    public init(role: String, content: String, thinking: String? = nil, toolCalls: [ToolCall]? = nil, toolName: String? = nil) {
        self.role = role
        self.content = content
        self.thinking = thinking
        self.toolCalls = toolCalls
        self.toolName = toolName
    }

    public static func user(_ text: String) -> ChatMessage { ChatMessage(role: "user", content: text) }
    public static func system(_ text: String) -> ChatMessage { ChatMessage(role: "system", content: text) }
    public static func tool(_ name: String, _ output: String) -> ChatMessage { ChatMessage(role: "tool", content: output, toolName: name) }

    enum CodingKeys: String, CodingKey {
        case role, content, thinking
        case toolCalls = "tool_calls"
        case toolName = "tool_name"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? "assistant"
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        thinking = try c.decodeIfPresent(String.self, forKey: .thinking)
        toolCalls = try c.decodeIfPresent([ToolCall].self, forKey: .toolCalls)
        toolName = try c.decodeIfPresent(String.self, forKey: .toolName)
    }
}

public struct ToolCall: Codable, Equatable, Sendable {
    public var function: FunctionCall
    public init(name: String, arguments: [String: JSONValue]) {
        function = FunctionCall(name: name, arguments: arguments)
    }
}

public struct FunctionCall: Codable, Equatable, Sendable {
    public var name: String
    public var arguments: [String: JSONValue]

    public init(name: String, arguments: [String: JSONValue]) {
        self.name = name
        self.arguments = arguments
    }

    enum CodingKeys: String, CodingKey { case name, arguments }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        // Arguments normally arrive as an object, but some models emit a JSON string.
        if let obj = try? c.decode([String: JSONValue].self, forKey: .arguments) {
            arguments = obj
        } else if let s = try? c.decode(String.self, forKey: .arguments),
                  let data = s.data(using: .utf8),
                  let obj = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
            arguments = obj
        } else {
            arguments = [:]
        }
    }
}

public struct ToolSchema: Encodable, Sendable {
    public let type = "function"
    public let function: Function
    public struct Function: Encodable, Sendable {
        public let name: String
        public let description: String
        public let parameters: JSONValue
    }
}

struct ChatRequest: Encodable {
    let model: String
    let messages: [ChatMessage]
    let tools: [ToolSchema]?
    let stream: Bool
    let think: Bool?
    let keepAlive: String
    let options: Options

    struct Options: Encodable {
        let numCtx: Int
        let temperature: Double
        enum CodingKeys: String, CodingKey {
            case numCtx = "num_ctx"
            case temperature
        }
    }

    enum CodingKeys: String, CodingKey {
        case model, messages, tools, stream, think, options
        case keepAlive = "keep_alive"
    }
}

/// One NDJSON line of a streaming /api/chat response.
public struct ChatChunk: Decodable, Sendable {
    public let message: ChatMessage?
    public let done: Bool
    public let error: String?
    public let promptEvalCount: Int?
    public let evalCount: Int?

    enum CodingKeys: String, CodingKey {
        case message, done, error
        case promptEvalCount = "prompt_eval_count"
        case evalCount = "eval_count"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = try c.decodeIfPresent(ChatMessage.self, forKey: .message)
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
        promptEvalCount = try c.decodeIfPresent(Int.self, forKey: .promptEvalCount)
        evalCount = try c.decodeIfPresent(Int.self, forKey: .evalCount)
    }
}

public struct LocalModel: Decodable, Sendable, Hashable {
    public let name: String
    public let size: Int64
}
