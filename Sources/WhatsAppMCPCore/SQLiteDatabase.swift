import Foundation
import SQLite3

final class ReadOnlyDatabase {
    private let handle: OpaquePointer

    struct OpenFailure: Error {
        let code: Int32
        let detail: String
        var systemErrno: Int32 = 0

        var isPermissionDenied: Bool {
            [EPERM, EACCES].contains(systemErrno) || code == SQLITE_AUTH || code == SQLITE_PERM
                || (code & 0xFF) == SQLITE_AUTH || (code & 0xFF) == SQLITE_PERM
        }
    }

    struct QueryFailure: Error {
        let detail: String
    }

    static func uri(for path: String, immutable: Bool = false) -> String {
        let unreserved = CharacterSet(
            charactersIn:
                "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/:@!$&'()*+,;=")
        let encoded = path.addingPercentEncoding(withAllowedCharacters: unreserved) ?? path
        return "file:\(encoded)?mode=ro" + (immutable ? "&immutable=1" : "")
    }

    static func hasJournalSidecars(path: String) -> Bool {
        FileManager.default.fileExists(atPath: path + "-wal")
            && FileManager.default.fileExists(atPath: path + "-shm")
    }

    static func openingURI(for path: String) -> String {
        uri(for: path, immutable: !hasJournalSidecars(path: path))
    }

    init(path: String, readTransaction: Bool = false) throws {
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(Self.openingURI(for: path), &connection, flags, nil)
        guard code == SQLITE_OK, let connection else {
            let detail =
                connection.map { String(cString: sqlite3_errmsg($0)) }
                ?? String(cString: sqlite3_errstr(code))
            let systemErrno = connection.map { sqlite3_system_errno($0) } ?? 0
            let extended = connection.map { sqlite3_extended_errcode($0) } ?? code
            if let connection { sqlite3_close_v2(connection) }
            throw OpenFailure(code: extended, detail: detail, systemErrno: systemErrno)
        }
        handle = connection

        if sqlite3_exec(connection, "PRAGMA query_only = ON", nil, nil, nil) != SQLITE_OK
            || (readTransaction && sqlite3_exec(connection, "BEGIN", nil, nil, nil) != SQLITE_OK)
        {
            let detail = String(cString: sqlite3_errmsg(connection))
            let extended = sqlite3_extended_errcode(connection)
            sqlite3_close_v2(connection)
            throw OpenFailure(code: extended, detail: detail)
        }

        sqlite3_create_function_v2(
            handle, "wa_contains", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil,
            containsImplementation, nil, nil, nil)
    }

    deinit { sqlite3_close_v2(handle) }

    func tableNames() throws -> Set<String> {
        var names: Set<String> = []
        try query("SELECT name FROM sqlite_master WHERE type = 'table'") { row in
            if let name = row.text(0) { names.insert(name) }
        }
        return names
    }

    func columnNames(of table: String) throws -> Set<String> {
        var names: Set<String> = []
        try query("PRAGMA table_info(\(table))") { row in
            if let name = row.text(1) { names.insert(name) }
        }
        return names
    }

    func query(_ sql: String, _ bindings: [SQLiteBinding] = [], row consume: (Row) throws -> Void)
        throws
    {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
            let statement
        else {
            let detail = String(cString: sqlite3_errmsg(handle))
            sqlite3_finalize(statement)
            throw QueryFailure(detail: detail)
        }
        defer { sqlite3_finalize(statement) }

        for (offset, binding) in bindings.enumerated() {
            binding.bind(to: statement, at: Int32(offset + 1))
        }

        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                try consume(Row(statement: statement))
            case SQLITE_DONE:
                return
            default:
                throw QueryFailure(detail: String(cString: sqlite3_errmsg(handle)))
            }
        }
    }

    enum SelectRefusal: Error, Equatable {
        case empty
        case notASingleSelect
        case notReadOnly
        case timedOut
        case blocked
        case failed(String)

        var detail: String {
            switch self {
            case .empty: "the statement is empty"
            case .notASingleSelect:
                "only one SELECT (or WITH … SELECT) statement is accepted, with no leading comment"
            case .notReadOnly: "the statement would change the database"
            case .timedOut:
                "the statement ran past its time limit and was stopped; narrow it with a WHERE "
                    + "clause on an indexed column, or a smaller offset, since skipped rows are read too"
            case .blocked:
                "the statement reads key material, raw protocol queues or a table the database "
                    + "does not declare, which no tool here returns"
            case .failed(let detail): detail
            }
        }
    }

    struct SelectedRows: Equatable {
        var columns: [String]
        var rows: [[String]]
        var moreRowsExist: Bool
        var clippedCells: Bool = false
        var cellWidth: Int = 0
        var rowsSkipped: Int = 0
    }

    func selectRows(
        _ sql: String, offset: Int = 0, maxRows: Int,
        maxTotalCharacters: Int = Configuration.longestQueryCharacters,
        timeLimit: TimeInterval = Configuration.queryTimeLimit
    ) throws -> SelectedRows {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SelectRefusal.empty }
        let upper = trimmed.uppercased()
        let startsWithSelect = ["SELECT", "WITH"].contains { keyword in
            guard upper.hasPrefix(keyword) else { return false }
            let next = upper.dropFirst(keyword.count).first
            return next == nil || !(next!.isLetter || next!.isNumber || next! == "_")
        }
        guard startsWithSelect else { throw SelectRefusal.notASingleSelect }

        var declared: Set<String> = ["sqlite_master", "sqlite_schema"]
        try query("SELECT name FROM sqlite_master WHERE type IN ('table', 'view')") { row in
            if let name = row.text(0) { declared.insert(name.lowercased()) }
        }
        let policy = ReadPolicy(declaredTables: declared)
        sqlite3_set_authorizer(handle, authorizeRead, Unmanaged.passUnretained(policy).toOpaque())
        defer {
            sqlite3_set_authorizer(handle, nil, nil)
            withExtendedLifetime(policy) {}
        }

        var prepared: OpaquePointer?
        var hasSecondStatement = false
        let accepted: Bool = trimmed.withCString { text in
            var tail: UnsafePointer<CChar>?
            guard sqlite3_prepare_v2(handle, text, -1, &prepared, &tail) == SQLITE_OK else {
                return false
            }
            guard let tail else { return true }
            var second: OpaquePointer?
            let code = sqlite3_prepare_v2(handle, tail, -1, &second, nil)
            if code != SQLITE_OK || second != nil { hasSecondStatement = true }
            sqlite3_finalize(second)
            return true
        }
        guard accepted, let statement = prepared else {
            let detail = String(cString: sqlite3_errmsg(handle))
            sqlite3_finalize(prepared)
            throw (detail.contains("not authorized") || detail.contains("is prohibited"))
                ? SelectRefusal.blocked : SelectRefusal.failed(detail)
        }
        defer { sqlite3_finalize(statement) }

        guard !hasSecondStatement else { throw SelectRefusal.notASingleSelect }
        guard sqlite3_stmt_readonly(statement) != 0 else { throw SelectRefusal.notReadOnly }

        let previousLengthLimit = sqlite3_limit(
            handle, SQLITE_LIMIT_LENGTH, Configuration.queryValueBytes)
        defer { sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, previousLengthLimit) }

        let deadline = Deadline(limit: timeLimit)
        let result: SelectedRows = try withExtendedLifetime(deadline) {
            sqlite3_progress_handler(
                handle, 1000,
                { context in
                    guard let context else { return 0 }
                    return Unmanaged<Deadline>.fromOpaque(context).takeUnretainedValue().expired
                        ? 1 : 0
                }, Unmanaged.passUnretained(deadline).toOpaque())
            defer { sqlite3_progress_handler(handle, 0, nil, nil) }

            let columnCount = sqlite3_column_count(statement)
            var result = SelectedRows(
                columns: (0..<columnCount).map { String(cString: sqlite3_column_name(statement, $0)) },
                rows: [], moreRowsExist: false)

            var totalCharacters = 0
            let cellLength = max(
                Self.narrowestCell,
                min(Configuration.cellWidth, maxTotalCharacters / max(1, Int(columnCount))))
            result.cellWidth = cellLength
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    if result.rowsSkipped < offset {
                        result.rowsSkipped += 1
                        continue
                    }
                    if result.rows.count == maxRows {
                        result.moreRowsExist = true
                        return result
                    }
                    var clipped = false
                    let row = (0..<columnCount).map {
                        Self.render(statement, $0, maxLength: cellLength, clipped: &clipped)
                    }
                    totalCharacters += row.reduce(0) { $0 + $1.count }
                    if totalCharacters > maxTotalCharacters, !result.rows.isEmpty {
                        result.moreRowsExist = true
                        return result
                    }
                    result.clippedCells = result.clippedCells || clipped
                    result.rows.append(row)
                case SQLITE_DONE:
                    return result
                case SQLITE_INTERRUPT:
                    throw SelectRefusal.timedOut
                default:
                    throw SelectRefusal.failed(String(cString: sqlite3_errmsg(handle)))
                }
            }
        }
        return result
    }

    private static let narrowestCell = 20

    private static func render(
        _ statement: OpaquePointer, _ index: Int32, maxLength: Int, clipped: inout Bool
    ) -> String {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_NULL:
            return "NULL"
        case SQLITE_INTEGER:
            return String(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT:
            return String(sqlite3_column_double(statement, index))
        case SQLITE_BLOB:
            return "<blob \(sqlite3_column_bytes(statement, index)) bytes>"
        default:
            guard let pointer = sqlite3_column_text(statement, index) else { return "NULL" }
            let text = String(cString: pointer)
            guard text.count > maxLength else { return text }
            clipped = true
            return String(text.prefix(maxLength - 1)) + "…"
        }
    }

    private final class Deadline {
        private let end: Date
        init(limit: TimeInterval) { end = Date(timeIntervalSinceNow: limit) }
        var expired: Bool { Date() > end }
    }

    struct Row {
        let statement: OpaquePointer

        func text(_ index: Int32) -> String? {
            guard let pointer = sqlite3_column_text(statement, index) else { return nil }
            return String(cString: pointer)
        }

        func int(_ index: Int32) -> Int64 { sqlite3_column_int64(statement, index) }

        func data(_ index: Int32) -> Data? {
            guard !isNull(index) else { return nil }
            let count = Int(sqlite3_column_bytes(statement, index))
            guard count > 0, let pointer = sqlite3_column_blob(statement, index) else {
                return Data()
            }
            return Data(bytes: pointer, count: count)
        }

        func bool(_ index: Int32) -> Bool { sqlite3_column_int64(statement, index) != 0 }

        func isNull(_ index: Int32) -> Bool {
            sqlite3_column_type(statement, index) == SQLITE_NULL
        }

        func optionalInt(_ index: Int32) -> Int64? {
            isNull(index) ? nil : sqlite3_column_int64(statement, index)
        }

        func optionalDouble(_ index: Int32) -> Double? {
            isNull(index) ? nil : sqlite3_column_double(statement, index)
        }

        func date(_ index: Int32) -> Date? {
            guard !isNull(index) else { return nil }
            return Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, index))
        }
    }
}

enum SQLiteBinding {
    case text(String)
    case int(Int64)
    case double(Double)
    case null

    private static let transient = unsafeBitCast(
        -1, to: sqlite3_destructor_type.self)

    func bind(to statement: OpaquePointer, at index: Int32) {
        switch self {
        case .text(let value):
            sqlite3_bind_text(statement, index, value, -1, Self.transient)
        case .int(let value):
            sqlite3_bind_int64(statement, index, value)
        case .double(let value):
            sqlite3_bind_double(statement, index, value)
        case .null:
            sqlite3_bind_null(statement, index)
        }
    }
}

private let containsImplementation:
    @convention(c) (OpaquePointer?, Int32, UnsafeMutablePointer<OpaquePointer?>?) -> Void = {
        context, count, arguments in
        guard count == 2, let arguments,
            let haystackBytes = sqlite3_value_text(arguments[0]),
            let needleBytes = sqlite3_value_text(arguments[1])
        else {
            sqlite3_result_int(context, 0)
            return
        }
        let haystack = String(cString: haystackBytes)
        let needle = String(cString: needleBytes)
        guard !needle.isEmpty else {
            sqlite3_result_int(context, 1)
            return
        }
        let found =
            haystack.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        sqlite3_result_int(context, found ? 1 : 0)
    }

let blockedReads: [(table: String, column: String?)] = [
    ("feature_key_store", nil),
    ("group_enc_key_mapping", nil),
    ("unordered_queue", nil),
    ("e2ee_queue", nil),
    ("chat_queue", nil),
    ("ZWAKEYVALUEELEMENT", "ZVALUE"),
    ("message_conditional_reveal", nil),
    ("*", "ZMEDIAKEY"),
    ("extended_media_item", "media_key"),
    ("pending_messages", "pending_message_data"),
    ("orphan_message_store", "orphan_content"),
    ("orphan_message_store", "orphan_message_stanza"),
    ("ai_thread_info", "mode_metadata"),
    ("ZWAZACCOUNT", "ZADDITIONALDATA"),
    ("dbstat", nil),
]

private final class ReadPolicy {
    let declaredTables: Set<String>

    init(declaredTables: Set<String>) {
        self.declaredTables = declaredTables
    }
}

private let authorizeRead:
    @convention(c) (
        UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
        UnsafePointer<CChar>?, UnsafePointer<CChar>?
    ) -> Int32 = { context, action, tableName, columnName, _, _ in
        guard action == SQLITE_READ else { return SQLITE_OK }
        guard let tableName, let context else { return SQLITE_DENY }
        let table = String(cString: tableName)
        let column = columnName.map { String(cString: $0) }
        let policy = Unmanaged<ReadPolicy>.fromOpaque(context).takeUnretainedValue()
        if column?.isEmpty == false, !policy.declaredTables.contains(table.lowercased()) {
            return SQLITE_DENY
        }
        let blocked = blockedReads.contains { rule in
            (rule.table == "*" || rule.table.caseInsensitiveCompare(table) == .orderedSame)
                && (rule.column == nil
                    || rule.column?.caseInsensitiveCompare(column ?? "") == .orderedSame)
        }
        return blocked ? SQLITE_DENY : SQLITE_OK
    }
