import Foundation

public struct MessageQuery: Sendable, Equatable {
    public var chatID: Int64?
    public var text: String?
    public var from: Date?
    public var before: Date?
    public var fromMe: Bool?
    public var kinds: [MediaKind]
    public var starredOnly: Bool
    public var limit: Int
    public var offset: Int
    public var newestFirst: Bool

    public init(
        chatID: Int64? = nil, text: String? = nil, from: Date? = nil, before: Date? = nil,
        fromMe: Bool? = nil, kinds: [MediaKind] = [], starredOnly: Bool = false,
        limit: Int = Configuration.defaultMessageLimit, offset: Int = 0, newestFirst: Bool = true
    ) {
        self.chatID = chatID
        self.text = text
        self.from = from
        self.before = before
        self.fromMe = fromMe
        self.kinds = kinds
        self.starredOnly = starredOnly
        self.limit = limit
        self.offset = offset
        self.newestFirst = newestFirst
    }
}

public struct ChatPage: Sendable, Equatable {
    public let rows: [Chat]
    public let total: Int
    public let archivedNotShown: Int
    public let hiddenNotShown: Int

    public init(rows: [Chat], total: Int, archivedNotShown: Int = 0, hiddenNotShown: Int = 0) {
        self.rows = rows
        self.total = total
        self.archivedNotShown = archivedNotShown
        self.hiddenNotShown = hiddenNotShown
    }
}

public struct ChatQuery: Sendable, Equatable {
    public var name: String?
    public var kinds: [ChatKind]
    public var includeArchived: Bool
    public var includeHidden: Bool
    public var limit: Int
    public var offset: Int

    public init(
        name: String? = nil, kinds: [ChatKind] = [], includeArchived: Bool = false,
        includeHidden: Bool = false, limit: Int = Configuration.defaultLimit, offset: Int = 0
    ) {
        self.name = name
        self.kinds = kinds
        self.includeArchived = includeArchived
        self.includeHidden = includeHidden
        self.limit = limit
        self.offset = offset
    }
}

public enum StoreAvailability: Sendable, Equatable {
    case ready
    case databaseMissing(path: String)
    case accessDenied(path: String)
    case databaseUnreadable(path: String, detail: String)
    case schemaUnexpected(missingTables: [String])

    public var isUsable: Bool { self == .ready }
}

public protocol WhatsAppStore: Sendable {
    func availability() -> StoreAvailability
    func databaseInfo() -> DatabaseInfo

    func chats(matching query: ChatQuery) async throws -> ChatPage
    func chat(id: Int64) async throws -> Chat?
    func messages(matching query: MessageQuery) async throws -> MessagePage

    func message(id: Int64) async throws -> Message?

    func media(matching query: MessageQuery) async throws -> MessagePage

    func group(chatID: Int64) async throws -> Group?
}
