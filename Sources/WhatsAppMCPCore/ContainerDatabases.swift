import Foundation
import SQLite3

public enum AllowedDatabase: String, CaseIterable, Sendable {
    case chatStorage = "ChatStorage"
    case contacts = "ContactsV2"
    case callHistory = "CallHistory"
    case labels = "Labels"
    case location = "Location"
    case sticker = "Sticker"
    case lid = "LID"
    case emoji = "emoji"
    case localKeyValue = "LocalKeyValue"
    case backedUpKeyValue = "BackedUpKeyValue"
    case extendedChat = "ExtChatDB"
    case status = "statusDB"
    case messagingInfrastructure = "MessagingInfraDB_v2"
    case chatSearch = "fts"
    case channelSearch = "channels-fts"

    public var relativePath: String {
        switch self {
        case .chatStorage: "ChatStorage.sqlite"
        case .contacts: "ContactsV2.sqlite"
        case .callHistory: "CallHistory.sqlite"
        case .labels: "Labels.sqlite"
        case .location: "Location.sqlite"
        case .sticker: "Sticker.sqlite"
        case .lid: "LID.sqlite"
        case .emoji: "emoji.sqlite"
        case .localKeyValue: "LocalKeyValue.sqlite"
        case .backedUpKeyValue: "BackedUpKeyValue.sqlite"
        case .extendedChat: "ExtChatDB/ExtChatDatabase.sqlite"
        case .status: "statusDB/Status.sqlite"
        case .messagingInfrastructure: "MessagingInfraDB_v2/MessagingInfraDatabase.sqlite"
        case .chatSearch: "fts/ChatSearchV5f.sqlite"
        case .channelSearch: "channels-fts/NewsletterChatSearchV1f.sqlite"
        }
    }

}

public struct SourceInfo: Sendable, Equatable {
    public let database: AllowedDatabase
    public let readAt: Date
    public let walBytes: Int64?
}

public enum SourceError: Error, Equatable {
    case sourceMissing(AllowedDatabase)
    case accessDenied(AllowedDatabase, String)
    case readFailed(AllowedDatabase, String)

    var toolError: ToolError {
        if case .accessDenied(_, let path) = self { return .accessDenied(path) }
        return .storeFailure(message)
    }

    public var message: String {
        switch self {
        case .sourceMissing(let database):
            "\(database.rawValue) is not in WhatsApp's container on this Mac — this WhatsApp "
                + "version may not have that database."
        case .accessDenied(_, let path):
            ToolError.accessDeniedMessage(path)
        case .readFailed(let database, let detail):
            "Could not read \(database.rawValue): \(detail)"
        }
    }
}

public struct ContainerDatabases: Sendable {
    public let containerDirectory: URL

    public init(containerDirectory: URL) {
        self.containerDirectory = containerDirectory
    }

    func open(_ database: AllowedDatabase) throws -> (database: ReadOnlyDatabase, info: SourceInfo) {
        let source = containerDirectory.appendingPathComponent(database.relativePath)
        switch FileAccess.probe(source.path) {
        case .missing: throw SourceError.sourceMissing(database)
        case .denied: throw SourceError.accessDenied(database, source.path)
        case .readable, .other: break
        }
        let readAt = Date()
        let connection: ReadOnlyDatabase
        do {
            connection = try ReadOnlyDatabase(path: source.path, readTransaction: true)
            _ = try connection.tableNames()
        } catch let failure as ReadOnlyDatabase.OpenFailure {
            if failure.isPermissionDenied { throw SourceError.accessDenied(database, source.path) }
            throw SourceError.readFailed(database, failure.detail)
        } catch let failure as ReadOnlyDatabase.QueryFailure {
            throw SourceError.readFailed(database, failure.detail)
        }
        let log = try? FileManager.default.attributesOfItem(atPath: source.path + "-wal")
        return (
            connection,
            SourceInfo(
                database: database, readAt: readAt,
                walBytes: (log?[.size] as? NSNumber)?.int64Value)
        )
    }
}
