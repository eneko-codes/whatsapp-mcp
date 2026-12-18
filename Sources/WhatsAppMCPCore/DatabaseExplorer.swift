import Foundation

public struct QueryResult: Sendable, Equatable {
    public var columns: [String]
    public var rows: [[String]]
    public var moreRowsExist: Bool
    public var clippedCells: Bool
    public var cellWidth: Int
    public var rowsSkipped: Int
    public var source: SourceInfo
}

public struct TableEntry: Sendable, Equatable {
    public var name: String
    public var kind: String
}

public protocol DatabaseExplorer: Sendable {
    func tables(in database: AllowedDatabase) throws -> (entries: [TableEntry], source: SourceInfo)
    func schema(of database: AllowedDatabase, table: String?) throws
        -> (statements: [String], source: SourceInfo)
    func select(
        _ sql: String, in database: AllowedDatabase, limit: Int, offset: Int, maxCharacters: Int
    ) throws -> QueryResult
}

public struct LiveDatabaseExplorer: DatabaseExplorer {
    private let databases: ContainerDatabases

    public init(databases: ContainerDatabases) {
        self.databases = databases
    }

    public func tables(in database: AllowedDatabase) throws -> (
        entries: [TableEntry], source: SourceInfo
    ) {
        let (connection, info) = try databases.open(database)
        var entries: [TableEntry] = []
        try connection.query(
            "SELECT name, type FROM sqlite_master WHERE type IN ('table', 'view') ORDER BY name"
        ) { row in
            entries.append(TableEntry(name: row.text(0) ?? "", kind: row.text(1) ?? ""))
        }
        return (entries, info)
    }

    public func schema(of database: AllowedDatabase, table: String?) throws -> (
        statements: [String], source: SourceInfo
    ) {
        let (connection, info) = try databases.open(database)
        var statements: [String] = []
        try connection.query(
            """
            SELECT sql FROM sqlite_master
            WHERE sql IS NOT NULL AND (?1 IS NULL OR tbl_name = ?1 COLLATE NOCASE)
            ORDER BY CASE type WHEN 'table' THEN 0 WHEN 'view' THEN 1 ELSE 2 END, name
            """,
            [table.map { .text($0) } ?? .null]
        ) { row in
            if let sql = row.text(0) { statements.append(sql) }
        }
        return (statements, info)
    }

    public func select(
        _ sql: String, in database: AllowedDatabase, limit: Int, offset: Int, maxCharacters: Int
    ) throws -> QueryResult {
        let (connection, info) = try databases.open(database)
        let selected = try connection.selectRows(
            sql, offset: offset, maxRows: limit, maxTotalCharacters: maxCharacters)
        return QueryResult(
            columns: selected.columns, rows: selected.rows, moreRowsExist: selected.moreRowsExist,
            clippedCells: selected.clippedCells, cellWidth: selected.cellWidth,
            rowsSkipped: selected.rowsSkipped, source: info)
    }

}
