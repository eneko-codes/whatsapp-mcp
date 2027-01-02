import Foundation
import Synchronization
import Testing

@testable import WhatsAppMCPCore

@Suite("What the sandbox allows and what the log keeps")
struct AccessAndLogTests {

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static let container = "/Library/Group Containers/group.net.whatsapp.WhatsApp.shared/"

    private func entitlements() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.root.appending(path: "Resources/entitlements.plist"))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test("The read-only exception names each database file with its -wal and -shm, and the media folder, and nothing else")
    func readOnlyExceptionIsTheListOfFiles() throws {
        let granted = try #require(
            try entitlements()["com.apple.security.temporary-exception.files.home-relative-path.read-only"] as? [String])
        var expected = Set<String>()
        for database in AllowedDatabase.allCases {
            for suffix in ["", "-wal", "-shm"] { expected.insert(Self.container + database.relativePath + suffix) }
        }
        expected.insert(Self.container + "Message/Media/")
        #expect(Set(granted) == expected)
        #expect(granted.count == expected.count)
    }

    @Test("No exception reaches the container itself or any key file")
    func keysStayOutside() throws {
        let everything = try entitlements().values.compactMap { $0 as? [String] }.flatMap { $0 }
        for entry in everything {
            #expect(entry != Self.container)
            #expect(!entry.contains("enc-key") && !entry.contains("Axolotl") && !entry.contains("BotPKICRL"))
        }
    }

    @Test("Write access is the log folder, and the folders the person chooses")
    func writesAreTheLogAndTheChosenFolders() throws {
        let granted = try entitlements()
        #expect(granted["com.apple.security.temporary-exception.files.home-relative-path.read-write"] as? [String] == ["/Library/Logs/codes.eneko.mcp/"])
        #expect(granted["com.apple.security.files.user-selected.read-write"] as? Bool == true)
        #expect(granted["com.apple.security.files.downloads.read-write"] == nil)
        #expect(granted["com.apple.security.temporary-exception.files.absolute-path.read-only"] == nil)
    }

    @Test("A path that only looks like the media folder is outside it")
    func mediaFolderIsMessageMedia() {
        let files = MediaFiles(containerDirectory: URL(fileURLWithPath: "/invented/container"))
        #expect(files.root.path == "/invented/container/Message/Media")
    }

    @Test("A name that is a phone number or an address never reaches the log; a person's name may")
    func readableNames() {
        #expect(ObjectNames.readable("+34 600 000 000", fallback: "individual chat") == "individual chat")
        #expect(ObjectNames.readable("600000000", fallback: "x") == "x")
        #expect(ObjectNames.readable("34600000000@s.whatsapp.net", fallback: "x") == "x")
        #expect(ObjectNames.readable("  ", fallback: "x") == "x")
        #expect(ObjectNames.readable("Robin Example", fallback: "x") == "Robin Example")
        #expect(ObjectNames.readable("Flat 4B", fallback: "x") == "Flat 4B")
    }

    private func logged(_ name: String, _ arguments: String, store: FakeWhatsAppStore) async -> (lines: [String], answer: String) {
        let lines = Mutex<[String]>([])
        let handler = WhatsAppMCPServer.handler(
            tools: WhatsAppTools(store: store, calendar: Fixtures.calendar), log: { line in lines.withLock { $0.append(line) } })
        let answer = await handler.respond(
            to: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"\#(name)","arguments":\#(arguments)}}"#) ?? ""
        return (lines.withLock { $0 }, answer)
    }

    private func withoutWhatChangesWithEveryCall(_ line: String) throws -> String {
        var fields = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        for changesWithEveryCall in ["time", "milliseconds", "call"] {
            #expect(fields.removeValue(forKey: changesWithEveryCall) != nil)
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
    }

    private func store() -> FakeWhatsAppStore {
        let store = FakeWhatsAppStore()
        store.chatsValue = [
            Fixtures.chat(id: 1, name: "Robin Example"),
            Fixtures.chat(id: 2, name: "+34 600 000 000"),
        ]
        store.messagesValue = [
            Fixtures.message(id: 10, chatID: 1, chatName: "Robin Example", text: "the secret phrase in a message"),
            Fixtures.message(id: 20, chatID: 2, chatName: "+34 600 000 000", text: "another private text"),
        ]
        return store
    }

    @Test("A search leaves chat names and message kinds with dates in the log, never the phrase, the texts or a number")
    func searchLog() async throws {
        let (lines, answer) = await logged(ToolCatalog.searchName, #"{"query":"secret phrase"}"#, store: store())
        #expect(answer.contains("the secret phrase in a message"))
        let line = try #require(lines.last)
        #expect(line.contains("Robin Example"))
        #expect(line.contains("text message in Robin Example, "))
        #expect(!line.contains("secret"))
        #expect(!line.contains("private text"))
        #expect(try !withoutWhatChangesWithEveryCall(line).contains("600"))
    }

    @Test("A chat list names a chat by its name, and a chat named by a phone number by its kind")
    func chatsLog() async throws {
        let (lines, answer) = await logged(ToolCatalog.chatsName, "{}", store: store())
        #expect(answer.contains("+34 600 000 000"))
        let line = try #require(lines.last)
        #expect(line.contains("Robin Example"))
        #expect(line.contains("individual chat"))
        #expect(try !withoutWhatChangesWithEveryCall(line).contains("600"))
        #expect(line.contains(#""identifier":"2""#))
    }

    @Test("A failure keeps the chat it was about and the kind of error, not its text")
    func failureLog() async throws {
        let (lines, _) = await logged(ToolCatalog.messageGetName, #"{"message_id":999}"#, store: store())
        let line = try #require(lines.last)
        #expect(line.contains("ToolError.messageNotFound"))
        #expect(line.contains(#""outcome":"failed""#))
        #expect(try !withoutWhatChangesWithEveryCall(line).contains("999"))
    }

    @Test("The database tools log the database, never the statement")
    func databaseLog() async throws {
        let (lines, _) = await logged(
            ToolCatalog.dbQueryName, #"{"db":"ChatStorage","sql":"SELECT ZTEXT FROM ZWAMESSAGE WHERE ZTEXT = 'private words'"}"#,
            store: store())
        let line = try #require(lines.last)
        #expect(!line.contains("private words"))
        #expect(!line.contains("SELECT"))
    }
}
