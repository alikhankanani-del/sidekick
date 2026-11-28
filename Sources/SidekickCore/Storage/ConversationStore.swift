import Foundation

/// What the chat UI shows. The model-facing history is kept separately in `messages`.
public struct ChatItem: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case user, assistant, tool, denied, error, info }
    public var id: UUID
    public var kind: Kind
    public var text: String
    public var detail: String?
    public var isError: Bool
    public var date: Date

    public init(id: UUID = UUID(), kind: Kind, text: String, detail: String? = nil, isError: Bool = false, date: Date = Date()) {
        self.id = id
        self.kind = kind
        self.text = text
        self.detail = detail
        self.isError = isError
        self.date = date
    }
}

public struct Conversation: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var created: Date
    public var updated: Date
    public var items: [ChatItem]
    public var messages: [ChatMessage]

    public init(id: UUID = UUID(), title: String = "New chat") {
        self.id = id
        self.title = title
        created = Date()
        updated = created
        items = []
        messages = []
    }
}

/// One JSON file per conversation in Application Support. Nothing leaves the Mac.
public struct ConversationStore: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sidekick/Conversations", isDirectory: true)
    }

    private func url(for id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).json") }

    public func save(_ c: Conversation) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var c = c
        // Keep files small: tool outputs in old history are rarely useful to the model again.
        if c.messages.count > 200 { c.messages = Array(c.messages.suffix(200)) }
        if c.items.count > 500 { c.items = Array(c.items.suffix(500)) }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(c).write(to: url(for: c.id), options: .atomic)
    }

    public func load(_ id: UUID) throws -> Conversation {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(Conversation.self, from: Data(contentsOf: url(for: id)))
    }

    /// Newest first.
    public func list() -> [Conversation] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
            .compactMap { try? load($0) }
            .sorted { $0.updated > $1.updated }
    }

    public func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(for: id))
    }
}
