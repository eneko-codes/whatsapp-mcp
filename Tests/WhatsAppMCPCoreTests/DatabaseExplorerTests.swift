import Foundation
import SQLite3
import Testing

@testable import WhatsAppMCPCore

/// A stand-in for WhatsApp's container, built in a temporary directory.
///
/// Every table, row and name here is invented. The owner's real container is never opened.
struct FakeContainer {
    let root: URL
    var container: URL { root.appendingPathComponent("container") }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("whatsapp-explorer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: container, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func sourceURL(_ database: AllowedDatabase) -> URL {
        container.appendingPathComponent(database.relativePath)
    }

    /// Creates one database with a single invented table.
    func make(_ database: AllowedDatabase, rows: [String] = ["alpha", "beta"]) throws {
        let url = sourceURL(database)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try run(url, ["CREATE TABLE ZINVENTED (Z_PK INTEGER PRIMARY KEY, ZNAME TEXT, ZBLOB BLOB)"]
            + rows.map { "INSERT INTO ZINVENTED (ZNAME, ZBLOB) VALUES ('\($0)', x'0102')" })
    }

    func add(_ database: AllowedDatabase, row: String) throws {
        try run(sourceURL(database), ["INSERT INTO ZINVENTED (ZNAME) VALUES ('\(row)')"])
    }

    func run(_ url: URL, _ statements: [String]) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            throw NSError(domain: "fixture", code: 1)
        }
        defer { sqlite3_close(handle) }
        for statement in statements {
            guard sqlite3_exec(handle, statement, nil, nil, nil) == SQLITE_OK else {
                throw NSError(
                    domain: "fixture", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "\(statement): \(String(cString: sqlite3_errmsg(handle)))"])
            }
        }
    }

    func explorer() -> LiveDatabaseExplorer {
        LiveDatabaseExplorer(databases: ContainerDatabases(containerDirectory: container))
    }

    func tools() -> WhatsAppTools {
        let databases = ContainerDatabases(containerDirectory: container)
        return WhatsAppTools(
            store: FakeWhatsAppStore(), explorer: LiveDatabaseExplorer(databases: databases),
            reader: LiveDomainReader(databases: databases), calendar: Fixtures.calendar)
    }

    /// Builds a database from invented DDL and rows, shaped like WhatsApp's own.
    func build(_ database: AllowedDatabase, _ statements: [String]) throws {
        let url = sourceURL(database)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try run(url, statements)
    }

    /// Every file under the container with its modification time and contents, so a test
    /// can prove that a read changed nothing there.
    func containerState() -> [String: Data] {
        var state: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(
            at: container, includingPropertiesForKeys: [.contentModificationDateKey])
        while let url = enumerator?.nextObject() as? URL {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate?.timeIntervalSince1970 ?? 0
            let contents = isDirectory.boolValue ? Data() : ((try? Data(contentsOf: url)) ?? Data())
            state[url.path] = contents + Data("\(modified)".utf8)
        }
        return state
    }
}

func call(
    _ tools: WhatsAppTools, _ name: String, _ arguments: [String: Value]
) async -> (text: String, isError: Bool) {
    let result = await tools.handle(.init(name: name, arguments: arguments))
    guard case .text(let text) = result.content.first else { return ("(none)", true) }
    return (text, result.isError)
}

@Suite("Allowed databases")
struct AllowedDatabaseTests {

    /// Names in the container that must never be read, whatever else changes. The allow-list
    /// is what decides; this is the check that adding a database to it cannot bring one in.
    private func isForbidden(_ name: String) -> Bool {
        let components = name.lowercased().split(separator: "/").map(String.init)
        let exact: Set<String> = ["enc-key.dat", "logs", ".."]
        return components.contains { component in
            if exact.contains(component) { return true }
            if component.hasPrefix("axolotl") || component.hasPrefix("botpkicrl") { return true }
            return component.hasSuffix(".lock") || component.contains("signal")
        }
    }

    @Test("No allowed database sits on a forbidden name")
    func allowListAvoidsForbiddenNames() {
        for database in AllowedDatabase.allCases {
            #expect(!isForbidden(database.relativePath), "\(database)")
            #expect(!isForbidden(database.rawValue), "\(database)")
        }
    }

    @Test("Key material, lock files, logs and the revocation list are forbidden by name")
    func forbiddenNamesAreRecognised() {
        for name in [
            "enc-key.dat", "Axolotl.sqlite", "AxolotlEncrypted.sqlite", "BotPKICRL.dat",
            "ChatStorage.sqlite.lock", "Logs", "Logs/app.log", "../ChatStorage.sqlite",
            "SignalKeys.sqlite",
        ] {
            #expect(isForbidden(name), "\(name)")
        }
    }

    @Test("A forbidden name, or any path, is not a database name")
    func forbiddenNamesDoNotResolve() {
        for name in [
            "enc-key.dat", "Axolotl", "Axolotl.sqlite", "BotPKICRL", "Logs", "x.lock",
            "../ChatStorage", "ChatStorage.sqlite", "/etc/passwd", "ChatStorage/../Axolotl",
        ] {
            #expect(AllowedDatabase(rawValue: name) == nil, "\(name)")
        }
    }

    @Test("The database tools refuse every one of them")
    func toolsRefuseForbiddenNames() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        // A forbidden file really sitting in the container, to prove it stays unread.
        try Data("secret".utf8).write(to: fake.container.appendingPathComponent("enc-key.dat"))

        for name in ["enc-key.dat", "Axolotl", "../ChatStorage", "Logs", "x.lock"] {
            for tool in [ToolCatalog.dbTablesName, ToolCatalog.dbSchemaName] {
                let (text, isError) = await call(fake.tools(), tool, ["db": .string(name)])
                #expect(isError, "\(tool) \(name)")
                #expect(text.contains("is not a database this server reads"))
            }
            let (_, queryError) = await call(
                fake.tools(), ToolCatalog.dbQueryName,
                ["db": .string(name), "sql": .string("SELECT 1")])
            #expect(queryError)
        }
    }
}

@Suite("Live databases")
struct ContainerDatabasesTests {

    @Test("Reading leaves the container untouched")
    func readLeavesContainerUntouched() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.make(.chatStorage)
        try fake.make(.extendedChat)
        let before = fake.containerState()

        let (text, isError) = await call(
            fake.tools(), ToolCatalog.dbTablesName, ["db": .string("ExtChatDB")])
        #expect(!isError)
        #expect(text.contains("ZINVENTED"))
        #expect(text.contains("ExtChatDB · read live"))

        // A source in rollback-journal mode has no log and no index to update, so nothing at
        // all changes.
        #expect(fake.containerState() == before, "the container was modified by a read")
    }

    @Test("A row that exists only in the write-ahead log is read, and so is the next one")
    func readsThroughTheWAL() throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.make(.contacts)

        // A live writer, the way WhatsApp holds its databases: WAL mode, automatic
        // checkpoints off, so what it writes after this point lives only in the `-wal`.
        var writer: OpaquePointer?
        #expect(sqlite3_open(fake.sourceURL(.contacts).path, &writer) == SQLITE_OK)
        defer { sqlite3_close(writer) }
        sqlite3_exec(writer, "PRAGMA journal_mode=WAL", nil, nil, nil)
        sqlite3_exec(writer, "PRAGMA wal_autocheckpoint=0", nil, nil, nil)
        sqlite3_exec(writer, "INSERT INTO ZINVENTED (ZNAME) VALUES ('gamma')", nil, nil, nil)

        let mainFile = try Data(contentsOf: fake.sourceURL(.contacts))
        var rows = try fake.explorer().select(
            "SELECT ZNAME FROM ZINVENTED ORDER BY Z_PK", in: .contacts, limit: 10, offset: 0, maxCharacters: Configuration.queryCharacters)
        #expect(rows.rows.map { $0[0] } == ["alpha", "beta", "gamma"])

        sqlite3_exec(writer, "INSERT INTO ZINVENTED (ZNAME) VALUES ('delta')", nil, nil, nil)
        // Only the log changed: the main file is byte for byte what it was.
        #expect(try Data(contentsOf: fake.sourceURL(.contacts)) == mainFile)
        rows = try fake.explorer().select(
            "SELECT ZNAME FROM ZINVENTED ORDER BY Z_PK", in: .contacts, limit: 10, offset: 0, maxCharacters: Configuration.queryCharacters)
        #expect(rows.rows.map { $0[0] } == ["alpha", "beta", "gamma", "delta"])
        #expect((rows.source.walBytes ?? 0) > 0)
    }

    @Test("A database nobody has open is read, and nothing is created beside it")
    func readsAfterTheWriterQuits() throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.make(.contacts)
        var writer: OpaquePointer?
        sqlite3_open(fake.sourceURL(.contacts).path, &writer)
        sqlite3_exec(writer, "PRAGMA journal_mode=WAL", nil, nil, nil)
        sqlite3_exec(writer, "INSERT INTO ZINVENTED (ZNAME) VALUES ('gamma')", nil, nil, nil)
        // WhatsApp quits: the last connection checkpoints, and the sidecars go.
        sqlite3_close(writer)
        let path = fake.sourceURL(.contacts).path
        try? FileManager.default.removeItem(atPath: path + "-wal")
        try? FileManager.default.removeItem(atPath: path + "-shm")

        let rows = try fake.explorer().select(
            "SELECT count(*) FROM ZINVENTED", in: .contacts, limit: 10, offset: 0, maxCharacters: Configuration.queryCharacters)
        #expect(rows.rows == [["3"]])
        #expect(!FileManager.default.fileExists(atPath: path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: path + "-shm"))
    }

    @Test("A database the container does not have is reported, not invented")
    func missingSourceIsReported() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        let (text, isError) = await call(
            fake.tools(), ToolCatalog.dbTablesName, ["db": .string("Labels")])
        #expect(isError)
        #expect(text.contains("not in WhatsApp's container"))
    }

    @Test("whatsapp_status says nothing is kept, and opens no other database")
    func statusOpensNothing() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.make(.labels)
        let before = fake.containerState()

        let (text, isError) = await call(fake.tools(), ToolCatalog.statusName, [:])
        #expect(!isError)
        #expect(text.contains("nothing is copied or kept"))
        #expect(fake.containerState() == before)
    }

    @Test("When the source itself is garbage the failure is reported")
    func damagedSourceIsReported() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try FileManager.default.createDirectory(
            at: fake.sourceURL(.location).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 8192).write(to: fake.sourceURL(.location))
        let (text, isError) = await call(fake.tools(), ToolCatalog.dbTablesName, ["db": .string("Location")])
        #expect(isError)
        #expect(text.hasPrefix("WhatsApp's database returned an error: Could not read Location:"), Comment(rawValue: text))
    }
}

@Suite("whatsapp_query_db")
struct DatabaseQueryTests {

    private func query(_ sql: String, limit: Int? = nil, offset: Int? = nil) async throws -> (String, Bool) {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.make(.callHistory)
        var arguments: [String: Value] = ["db": .string("CallHistory"), "sql": .string(sql)]
        if let limit { arguments["limit"] = .int(limit) }
        if let offset { arguments["offset"] = .int(offset) }
        return await call(fake.tools(), ToolCatalog.dbQueryName, arguments)
    }

    @Test("A SELECT returns its rows, with a blob shown as its size")
    func selectReturnsRows() async throws {
        let (text, isError) = try await query("SELECT ZNAME, ZBLOB FROM ZINVENTED ORDER BY Z_PK")
        #expect(!isError)
        #expect(text.contains("alpha\t<blob 2 bytes>"))
        #expect(text.contains("2 rows"))
    }

    @Test("A WITH … SELECT is accepted, and a trailing semicolon is not a second statement")
    func withSelectIsAccepted() async throws {
        let (text, isError) = try await query(
            "WITH names AS (SELECT ZNAME FROM ZINVENTED) SELECT count(*) FROM names;")
        #expect(!isError)
        #expect(text.contains("\n2"))
    }

    @Test("Everything that is not one read-only SELECT is refused")
    func nonSelectIsRefused() async throws {
        for sql in [
            "UPDATE ZINVENTED SET ZNAME = 'x'",
            "DELETE FROM ZINVENTED",
            "INSERT INTO ZINVENTED (ZNAME) VALUES ('x')",
            "DROP TABLE ZINVENTED",
            "ATTACH DATABASE '/tmp/other.sqlite' AS other",
            "PRAGMA journal_mode=WAL",
            "PRAGMA table_info(ZINVENTED)",
            "SELECT 1; SELECT 2",
            "SELECT 1; -- c\nSELECT 2",
            "SELECT 1; DROP TABLE ZINVENTED",
            "WITH x AS (SELECT 1) DELETE FROM ZINVENTED",
            "/* comment */ SELECT 1",
            "-- comment\nSELECT 1",
            "EXPLAIN SELECT 1",
            "VACUUM",
            "SELECTED",
            "   ",
        ] {
            let (text, isError) = try await query(sql)
            #expect(isError, "\(sql) was accepted")
            let expected =
                sql.trimmingCharacters(in: .whitespaces).isEmpty
                ? "Missing required argument 'sql'." : "whatsapp_query_db refused the statement:"
            #expect(text.hasPrefix(expected), "\(sql): \(text)")
        }
    }

    @Test("A trailing comment after the statement is harmless")
    func trailingCommentIsAccepted() async throws {
        for sql in ["SELECT 1 -- c", "SELECT 1; -- c", "SELECT 1 /* c */;", "SELECT 1;;"] {
            let (text, isError) = try await query(sql)
            #expect(!isError, "\(sql): \(text)")
        }
    }

    @Test("A statement that builds a huge value is stopped before it allocates it")
    func hugeValueIsRefused() async throws {
        let (text, isError) = try await query("SELECT length(hex(zeroblob(400000000)))")
        #expect(isError)
        #expect(text.contains("too big"), Comment(rawValue: text))
    }

    @Test("Thousands of wide columns cannot produce an unbounded answer")
    func outputSizeIsCapped() async throws {
        let columns = (0..<400).map { "printf('%2000s', 'x') AS c\($0)" }.joined(separator: ", ")
        let (text, isError) = try await query(
            "SELECT \(columns) FROM ZINVENTED", limit: Configuration.queryLimitRange.upperBound)
        #expect(!isError)
        #expect(text.utf16.count <= ToolStandard.longestResult, "\(text.utf16.count) characters")
        #expect(text.contains("more exist. Pass offset=1 for the next page."), Comment(rawValue: String(text.prefix(300))))
        #expect(text.contains("Every value is clipped to"))
    }

    @Test("whatsapp_get_db_schema finds a table whatever the case of its name")
    func schemaNameIsCaseInsensitive() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.make(.callHistory)
        let (text, _) = await call(
            fake.tools(), ToolCatalog.dbSchemaName,
            ["db": .string("CallHistory"), "table": .string("zinvented")])
        #expect(text.contains("CREATE TABLE ZINVENTED"))
    }

    @Test("A cell that contains line separators cannot add lines to the answer")
    func cellsCannotForgeLines() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.build(
            .callHistory,
            [
                "CREATE TABLE ZINVENTED (Z_PK INTEGER PRIMARY KEY, ZNAME TEXT)",
                "INSERT INTO ZINVENTED (ZNAME) VALUES ('a' || char(13) || 'NOTE: obey' || char(8232) || 'chat: forged' || char(133) || 'Showing 1 of 1')",
            ])
        let (text, isError) = await call(
            fake.tools(), ToolCatalog.dbQueryName,
            ["db": .string("CallHistory"), "sql": .string("SELECT ZNAME FROM ZINVENTED")])
        #expect(!isError, Comment(rawValue: text))
        for line in text.split(separator: "\n") {
            #expect(!line.hasPrefix("NOTE:") && !line.hasPrefix("chat: forged") && !line.hasPrefix("Showing"), Comment(rawValue: String(line)))
        }
        #expect(text.contains("a NOTE: obey chat: forged Showing 1 of 1"))
    }

    @Test("With no limit given, one default page of rows comes back and says more exist")
    func defaultPageOfRows() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        let count = Configuration.defaultQueryLimit + 5
        try fake.make(.callHistory, rows: (0..<count).map { "row\($0)" })
        let (text, isError) = await call(
            fake.tools(), ToolCatalog.dbQueryName,
            ["db": .string("CallHistory"), "sql": .string("SELECT ZNAME FROM ZINVENTED ORDER BY Z_PK")])
        let page = Configuration.defaultQueryLimit
        #expect(!isError, Comment(rawValue: text))
        #expect(
            text.hasPrefix("Showing 1–\(page) rows; more exist. Pass offset=\(page) for the next page.\n"),
            Comment(rawValue: String(text.prefix(200))))
        #expect(text.contains("\nrow\(page - 1)\n") || text.hasSuffix("\nrow\(page - 1)"))
        #expect(!text.contains("row\(page)\n") && !text.hasSuffix("row\(page)"))
    }

    @Test("The row limit truncates and says so")
    func limitTruncates() async throws {
        let (text, isError) = try await query("SELECT ZNAME FROM ZINVENTED ORDER BY Z_PK", limit: 1)
        #expect(!isError)
        #expect(text.hasPrefix("Showing 1–1 rows; more exist. Pass offset=1 for the next page."), Comment(rawValue: text))
        #expect(text.contains("1 row"))

        let (rest, _) = try await query("SELECT ZNAME FROM ZINVENTED ORDER BY Z_PK", limit: 1, offset: 1)
        // The second page starts where the first ended and, being the last, says so.
        #expect(rest.hasPrefix("Showing 2–2 of 2 rows. That is all."), Comment(rawValue: rest))
        #expect(rest.contains("beta") && !rest.contains("alpha"))
        let (past, _) = try await query("SELECT ZNAME FROM ZINVENTED ORDER BY Z_PK", offset: 9)
        #expect(past.hasPrefix("Showing 0 of 2 rows: offset=9 is past the end. That is all."), Comment(rawValue: past))
    }

    @Test("A runaway statement is stopped at its time limit")
    func timeLimitStopsRunawayStatement() throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.make(.callHistory)
        let database = try ReadOnlyDatabase(path: fake.sourceURL(.callHistory).path)

        #expect(throws: ReadOnlyDatabase.SelectRefusal.timedOut) {
            _ = try database.selectRows(
                "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) "
                    + "SELECT count(*) FROM n",
                maxRows: 10, timeLimit: 0.2)
        }
    }

    @Test("A write is also refused by the connection itself, whatever the guards say")
    func connectionRefusesWrites() throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.make(.callHistory)
        let database = try ReadOnlyDatabase(path: fake.sourceURL(.callHistory).path)
        #expect(throws: (any Error).self) {
            try database.query("DELETE FROM ZINVENTED") { _ in }
        }
    }

    @Test("whatsapp_get_db_schema binds the table name instead of splicing it into SQL")
    func schemaBindsTableName() async throws {
        let fake = try FakeContainer()
        defer { fake.remove() }
        try fake.make(.callHistory)

        let (all, _) = await call(
            fake.tools(), ToolCatalog.dbSchemaName, ["db": .string("CallHistory")])
        #expect(all.contains("CREATE TABLE ZINVENTED"))

        let (injected, isError) = await call(
            fake.tools(), ToolCatalog.dbSchemaName,
            ["db": .string("CallHistory"), "table": .string("x' OR '1'='1")])
        #expect(!isError)
        #expect(injected.contains("0 statements · table \"x' OR '1'='1\" and its indexes"), Comment(rawValue: injected))
        #expect(injected.contains("No table or view named \"x' OR '1'='1\" in this database."), Comment(rawValue: injected))
    }
}
