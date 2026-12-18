import Foundation

public struct Configuration: Sendable, Equatable {


    public static let offsetRange = 0...10_000_000

    public static let identifierRange = 1...9_007_199_254_740_991
    public static let labelIdentifierRange = 0...9_007_199_254_740_991

    public static let limitRange = 1...200
    public static let defaultLimit = 50

    public static let messageLimitRange = 1...100
    public static let defaultMessageLimit = 30

    public static let tableLimitRange = 1...500
    public static let defaultTableLimit = 200

    public static let schemaLimitRange = 1...50
    public static let defaultSchemaLimit = 10

    public static let queryLimitRange = 1...200
    public static let defaultQueryLimit = 50
    public static let queryCharacters = ToolStandard.usualPage
    public static let longestQueryCharacters = ToolStandard.longestResult / 2
    public static let queryTimeLimit: TimeInterval = 5
    public static let queryValueBytes: Int32 = 10_000_000


    public static let textWidth = 160
    public static let titleWidth = 80
    public static let linkWidth = 160
    public static let reactionsWidth = 24
    public static let participantsWidth = 200
    public static let cellWidth = 500
    public static let errorDetailWidth = 1_000


    public static let maxCharactersRange = 1...(ToolStandard.longestResult / 2)
    public static let defaultMaxCharacters = ToolStandard.usualPage


    public static let exportRange = 1...50
    public static let exportBudget = Duration.seconds(120)


    public static let callTimeout = Duration.seconds(180)

    public var databasePath: String = Configuration.defaultDatabasePath

    public static var downloadsDirectory: URL {
        UserHome.url.appendingPathComponent("Downloads", isDirectory: true)
    }

    public init() {}

    public var containerDirectory: URL {
        URL(fileURLWithPath: databasePath).deletingLastPathComponent()
    }

    static let grantFolder = "~/Library/Group Containers/group.net.whatsapp.WhatsApp.shared"

    public static var defaultDatabasePath: String {
        UserHome.url
            .appendingPathComponent(
                "Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite"
            )
            .path
    }

    public static func parse(_ arguments: [String]) -> Configuration {
        var configuration = Configuration()
        var index = 0
        while index < arguments.count {
            let flag = arguments[index]
            let value = index + 1 < arguments.count ? arguments[index + 1] : nil

            let path = value.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : UserHome.expandingTilde(in: $0) }

            switch flag {
            case "--database":
                if let path { configuration.databasePath = path }
                index += 2

            default:
                index += 1
            }
        }
        return configuration
    }
}
