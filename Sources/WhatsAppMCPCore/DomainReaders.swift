import Foundation



public struct CallEvent: Sendable, Equatable {
    public var id: Int64
    public var date: Date?
    public var durationSeconds: Double?
    public var outcomeCode: Int64?
    public var incoming: Bool?
    public var missed: Bool?
    public var missedReasonCode: Int64?
    public var video: Bool?
    public var groupJID: String?
    public var creatorJID: String?
    public var participants: [String]
}

public struct CallQuery: Sendable, Equatable {
    public var from: Date?
    public var before: Date?
    public var newestFirst = true
    public var limit = Configuration.defaultLimit
    public var offset = 0
    public init() {}
}

public struct LocationSharing: Sendable, Equatable {
    public struct Outgoing: Sendable, Equatable {
        public var chat: String?
        public var participant: String?
        public var started: Date?
        public var ends: Date?
    }
    public struct Recipient: Sendable, Equatable {
        public var chat: String?
        public var jid: String?
        public var expires: Date?
    }
    public var outgoing: [Outgoing]
    public var recipients: [Recipient]
    public var outgoingTotal: Int
    public var recipientTotal: Int

}

public struct Label: Sendable, Equatable {
    public var id: Int64
    public var name: String?
    public var colorID: Int64?
    public var active: Bool?
    public var labeledCount: Int
}

public struct LabeledEntity: Sendable, Equatable {
    public var entityType: Int64?
    public var contactJID: String?
    public var entityKey: String?
    public var date: Date?
}

public struct AddressBookEntry: Sendable, Equatable {
    public var id: Int64
    public var fullName: String?
    public var businessName: String?
    public var phoneNumber: String?
    public var lid: String?
    public var whatsappID: String?
    public var username: String?
    public var about: String?
}

public struct AddressBookQuery: Sendable, Equatable {
    public var name: String?
    public var limit = Configuration.defaultLimit
    public var offset = 0
    public init() {}
}

public struct LIDMatch: Sendable, Equatable {
    public var lid: String?
    public var phoneNumber: String?
    public var displayName: String?
    public var username: String?
    public var pushName: String?
    public var source: String
}

public struct Channel: Sendable, Equatable {
    public var jid: String
    public var name: String?
    public var addedByLID: String?
    public var addedByName: String?
}

public protocol DomainReader: Sendable {
    func calls(matching query: CallQuery) throws
        -> (calls: [CallEvent], total: Int, source: SourceInfo)
    func locationSharing(limit: Int, offset: Int) throws
        -> (sharing: LocationSharing, source: SourceInfo)
    func labels() throws -> (labels: [Label], source: SourceInfo)
    func labeledEntities(labelID: Int64, limit: Int, offset: Int) throws
        -> (label: Label?, entities: [LabeledEntity], total: Int, source: SourceInfo)
    func addressBook(matching query: AddressBookQuery) throws
        -> (entries: [AddressBookEntry], total: Int, source: SourceInfo)
    func lidLookup(_ value: String) throws
        -> (matches: [LIDMatch], sources: [SourceInfo], notes: [String])
    func channels(name: String?, limit: Int, offset: Int) throws
        -> (channels: [Channel], total: Int, source: SourceInfo)
}


public struct LiveDomainReader: DomainReader {
    private let databases: ContainerDatabases

    public init(databases: ContainerDatabases) {
        self.databases = databases
    }

    private func open(_ database: AllowedDatabase, requires needs: [String: [String]]) throws
        -> (ReadOnlyDatabase, SourceInfo)
    {
        let (connection, info) = try databases.open(database)
        var missing: [String] = []
        for (table, columns) in needs.sorted(by: { $0.key < $1.key }) {
            let present = try connection.columnNames(of: table)
            if present.isEmpty {
                missing.append(table)
            } else {
                missing += columns.filter { !present.contains($0) }.map { "\(table).\($0)" }
            }
        }
        guard missing.isEmpty else {
            throw ToolError.storeFailure(
                "\(database.rawValue) does not have \(missing.joined(separator: ", ")). WhatsApp's "
                    + "layout is undocumented and this version of it differs from the one this "
                    + "server was written against; use whatsapp_get_db_schema to see what is there.")
        }
        return (connection, info)
    }


    public func calls(matching query: CallQuery) throws
        -> (calls: [CallEvent], total: Int, source: SourceInfo)
    {
        let (database, info) = try open(
            .callHistory,
            requires: [
                "ZWACDCALLEVENT": [
                    "Z_PK", "ZDATE", "ZDURATION", "ZOUTCOME", "ZGROUPJIDSTRING",
                    "ZGROUPCALLCREATORUSERJIDSTRING", "Z1CALLEVENTS",
                ],
                "ZWAAGGREGATECALLEVENT": [
                    "Z_PK", "ZINCOMING", "ZMISSED", "ZMISSEDREASON", "ZVIDEO",
                ],
                "ZWACDCALLEVENTPARTICIPANT": ["Z_PK", "ZJIDSTRING", "Z1PARTICIPANTS"],
            ])
        var calls: [CallEvent] = []
        var aggregateIDs: [Int64?] = []
        let direction = query.newestFirst ? "DESC" : "ASC"
        let range = [Self.bind(query.from), Self.bind(query.before)]
        let total = try Self.count(
            database,
            "SELECT count(*) FROM ZWACDCALLEVENT c WHERE (?1 IS NULL OR c.ZDATE >= ?1) AND (?2 IS NULL OR c.ZDATE < ?2)",
            range)
        try database.query(
            """
            SELECT c.Z_PK, c.ZDATE, c.ZDURATION, c.ZOUTCOME, c.ZGROUPJIDSTRING,
                   c.ZGROUPCALLCREATORUSERJIDSTRING, a.ZINCOMING, a.ZMISSED, a.ZMISSEDREASON,
                   a.ZVIDEO, c.Z1CALLEVENTS
            FROM ZWACDCALLEVENT c
            LEFT JOIN ZWAAGGREGATECALLEVENT a ON a.Z_PK = c.Z1CALLEVENTS
            WHERE (?1 IS NULL OR c.ZDATE >= ?1) AND (?2 IS NULL OR c.ZDATE < ?2)
            ORDER BY c.ZDATE \(direction), c.Z_PK \(direction)
            LIMIT ?3 OFFSET ?4
            """,
            range + [.int(Int64(query.limit)), .int(Int64(query.offset))]
        ) { row in
            calls.append(
                CallEvent(
                    id: row.int(0), date: row.date(1), durationSeconds: row.optionalDouble(2),
                    outcomeCode: row.optionalInt(3), incoming: row.isNull(6) ? nil : row.bool(6),
                    missed: row.isNull(7) ? nil : row.bool(7), missedReasonCode: row.optionalInt(8),
                    video: row.isNull(9) ? nil : row.bool(9),
                    groupJID: Self.nonEmpty(row.text(4)), creatorJID: Self.nonEmpty(row.text(5)),
                    participants: []))
            aggregateIDs.append(row.optionalInt(10))
        }
        for index in calls.indices {
            guard let aggregateID = aggregateIDs[index] else { continue }
            try database.query(
                "SELECT ZJIDSTRING FROM ZWACDCALLEVENTPARTICIPANT WHERE Z1PARTICIPANTS = ? ORDER BY Z_PK",
                [.int(aggregateID)]
            ) { row in
                if let jid = Self.nonEmpty(row.text(0)) { calls[index].participants.append(jid) }
            }
        }
        return (calls, total, info)
    }


    public func locationSharing(limit: Int, offset: Int) throws
        -> (sharing: LocationSharing, source: SourceInfo)
    {
        let (database, info) = try open(
            .location,
            requires: [
                "ZWALOCATIONSENDER": ["Z_PK", "ZCHAT", "ZPARTICIPANT", "ZTIMESTAMP", "ZENDDATE"],
                "ZWAFINALLOCATIONRECIPIENT": ["Z_PK", "ZCHATJID", "ZJID", "ZEXPIRATION"],
            ])
        let outgoingTotal = try Self.count(database, "SELECT count(*) FROM ZWALOCATIONSENDER")
        let recipientTotal = try Self.count(
            database, "SELECT count(*) FROM ZWAFINALLOCATIONRECIPIENT")
        var sharing = LocationSharing(
            outgoing: [], recipients: [], outgoingTotal: outgoingTotal,
            recipientTotal: recipientTotal)
        let outgoingLimit = max(0, min(limit, outgoingTotal - offset))
        let recipientOffset = max(0, offset - outgoingTotal)
        let recipientLimit = limit - outgoingLimit
        try database.query(
            """
            SELECT ZCHAT, ZPARTICIPANT, ZTIMESTAMP, ZENDDATE
            FROM ZWALOCATIONSENDER ORDER BY ZTIMESTAMP DESC, Z_PK DESC LIMIT ? OFFSET ?
            """, [.int(Int64(outgoingLimit)), .int(Int64(min(offset, outgoingTotal)))]
        ) { row in
            sharing.outgoing.append(
                .init(
                    chat: Self.nonEmpty(row.text(0)), participant: Self.nonEmpty(row.text(1)),
                    started: row.date(2), ends: row.date(3)))
        }
        try database.query(
            """
            SELECT ZCHATJID, ZJID, ZEXPIRATION FROM ZWAFINALLOCATIONRECIPIENT
            ORDER BY ZEXPIRATION DESC, Z_PK DESC LIMIT ? OFFSET ?
            """,
            [.int(Int64(recipientLimit)), .int(Int64(recipientOffset))]
        ) { row in
            sharing.recipients.append(
                .init(
                    chat: Self.nonEmpty(row.text(0)), jid: Self.nonEmpty(row.text(1)),
                    expires: row.date(2)))
        }
        return (sharing, info)
    }


    private static let labelTables: [String: [String]] = [
        "ZWASMBLABEL": [
            "Z_PK", "ZLABELID", "ZNAME", "ZCOLORID", "ZISACTIVE", "ZORDERINDEX",
        ],
        "Z_1PROXIES": ["Z_1LABELS", "Z_2PROXIES"],
        "ZWASMBLABELEDENTITYPROXY": ["Z_PK", "ZENTITYTYPE", "ZCONTACTJID", "ZENTITYKEY", "ZDATE"],
    ]

    public func labels() throws -> (labels: [Label], source: SourceInfo) {
        let (database, info) = try open(.labels, requires: Self.labelTables)
        return (try labelRows(database), info)
    }

    private func labelRows(_ database: ReadOnlyDatabase) throws -> [Label] {
        var labels: [Label] = []
        try database.query(
            """
            SELECT l.ZLABELID, l.ZNAME, l.ZCOLORID, l.ZISACTIVE,
                   (SELECT count(*) FROM Z_1PROXIES p WHERE p.Z_1LABELS = l.Z_PK)
            FROM ZWASMBLABEL l ORDER BY l.ZORDERINDEX, l.ZLABELID, l.Z_PK
            """
        ) { row in
            labels.append(
                Label(
                    id: row.int(0), name: Self.nonEmpty(row.text(1)), colorID: row.optionalInt(2),
                    active: row.isNull(3) ? nil : row.bool(3), labeledCount: Int(row.int(4))))
        }
        return labels
    }

    public func labeledEntities(labelID: Int64, limit: Int, offset: Int) throws
        -> (label: Label?, entities: [LabeledEntity], total: Int, source: SourceInfo)
    {
        let (database, info) = try open(.labels, requires: Self.labelTables)
        let joined = """
            FROM ZWASMBLABEL l
            JOIN Z_1PROXIES p ON p.Z_1LABELS = l.Z_PK
            JOIN ZWASMBLABELEDENTITYPROXY e ON e.Z_PK = p.Z_2PROXIES
            WHERE l.ZLABELID = ?
            """
        let total = try Self.count(database, "SELECT count(*) \(joined)", [.int(labelID)])
        var entities: [LabeledEntity] = []
        try database.query(
            """
            SELECT e.ZENTITYTYPE, e.ZCONTACTJID, e.ZENTITYKEY, e.ZDATE
            \(joined)
            ORDER BY e.ZDATE DESC, e.Z_PK DESC, l.Z_PK LIMIT ? OFFSET ?
            """, [.int(labelID), .int(Int64(limit)), .int(Int64(offset))]
        ) { row in
            entities.append(
                LabeledEntity(
                    entityType: row.optionalInt(0), contactJID: Self.nonEmpty(row.text(1)),
                    entityKey: Self.nonEmpty(row.text(2)), date: row.date(3)))
        }
        let label = try labelRows(database).first { $0.id == labelID }
        return (label, entities, total, info)
    }


    public func addressBook(matching query: AddressBookQuery) throws
        -> (entries: [AddressBookEntry], total: Int, source: SourceInfo)
    {
        let (database, info) = try open(
            .contacts,
            requires: [
                "ZWAADDRESSBOOKCONTACT": [
                    "Z_PK", "ZFULLNAME", "ZGIVENNAME", "ZLASTNAME", "ZBUSINESSNAME",
                    "ZPHONENUMBER", "ZLID", "ZWHATSAPPID", "ZUSERNAME", "ZABOUTTEXT",
                ]
            ])
        let matching = """
            FROM ZWAADDRESSBOOKCONTACT
            WHERE ?1 IS NULL OR wa_contains(
                coalesce(ZFULLNAME, '') || char(10) || coalesce(ZGIVENNAME, '') || char(10)
                || coalesce(ZLASTNAME, '') || char(10) || coalesce(ZBUSINESSNAME, '') || char(10)
                || coalesce(ZPHONENUMBER, '') || char(10) || coalesce(ZLID, '') || char(10)
                || coalesce(ZWHATSAPPID, '') || char(10) || coalesce(ZUSERNAME, '') || char(10)
                || coalesce(ZABOUTTEXT, ''), ?1)
            """
        let name: SQLiteBinding = query.name.map { .text($0) } ?? .null
        let total = try Self.count(database, "SELECT count(*) \(matching)", [name])
        var entries: [AddressBookEntry] = []
        try database.query(
            """
            SELECT Z_PK, ZFULLNAME, ZBUSINESSNAME, ZPHONENUMBER, ZLID, ZWHATSAPPID, ZUSERNAME,
                   ZABOUTTEXT
            \(matching)
            ORDER BY coalesce(ZFULLNAME, ZBUSINESSNAME, ''), Z_PK LIMIT ?2 OFFSET ?3
            """,
            [name, .int(Int64(query.limit)), .int(Int64(query.offset))]
        ) { row in
            entries.append(
                AddressBookEntry(
                    id: row.int(0), fullName: Self.nonEmpty(row.text(1)),
                    businessName: Self.nonEmpty(row.text(2)), phoneNumber: Self.nonEmpty(row.text(3)),
                    lid: Self.nonEmpty(row.text(4)), whatsappID: Self.nonEmpty(row.text(5)),
                    username: Self.nonEmpty(row.text(6)), about: Self.nonEmpty(row.text(7))))
        }
        return (entries, total, info)
    }


    public func lidLookup(_ value: String) throws
        -> (matches: [LIDMatch], sources: [SourceInfo], notes: [String])
    {
        let bare =
            value.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init) ?? value
        guard !bare.isEmpty else {
            throw ToolError.badArgument(name: "value", reason: "give a LID or a phone number")
        }
        var matches: [LIDMatch] = []
        var sources: [SourceInfo] = []
        var notes: [String] = []

        let (lidDatabase, lidInfo) = try open(
            .lid,
            requires: [
                "ZWAPHONENUMBERLIDPAIR": ["ZLID", "ZPHONENUMBER"],
                "ZWALIDPROPERTIES": ["ZLID", "ZDISPLAYNAME", "ZUSERNAME"],
            ])
        sources.append(lidInfo)
        try lidDatabase.query(
            """
            SELECT ZLID, ZPHONENUMBER FROM ZWAPHONENUMBERLIDPAIR
            WHERE ZLID = ?1 OR substr(ZLID, 1, length(?1) + 1) = ?1 || '@'
               OR ZPHONENUMBER = ?1 OR substr(ZPHONENUMBER, 1, length(?1) + 1) = ?1 || '@'
            ORDER BY ZLID, ZPHONENUMBER
            """, [.text(bare)]
        ) { row in
            matches.append(
                LIDMatch(
                    lid: Self.nonEmpty(row.text(0)), phoneNumber: Self.nonEmpty(row.text(1)),
                    displayName: nil, username: nil, pushName: nil,
                    source: "LID.ZWAPHONENUMBERLIDPAIR"))
        }
        try lidDatabase.query(
            """
            SELECT ZLID, ZDISPLAYNAME, ZUSERNAME FROM ZWALIDPROPERTIES
            WHERE ZLID = ?1 OR substr(ZLID, 1, length(?1) + 1) = ?1 || '@'
            ORDER BY ZLID, ZDISPLAYNAME, ZUSERNAME
            """, [.text(bare)]
        ) { row in
            matches.append(
                LIDMatch(
                    lid: Self.nonEmpty(row.text(0)), phoneNumber: nil,
                    displayName: Self.nonEmpty(row.text(1)), username: Self.nonEmpty(row.text(2)),
                    pushName: nil, source: "LID.ZWALIDPROPERTIES"))
        }

        do {
            let (extended, extendedInfo) = try open(
                .extendedChat,
                requires: [
                    "contact_metadata": [
                        "contact_lid", "contact_pn", "contact_username", "contact_push_name",
                    ]
                ])
            sources.append(extendedInfo)
            try extended.query(
                """
                SELECT contact_lid, contact_pn, contact_username, contact_push_name
                FROM contact_metadata
                WHERE contact_lid = ?1 OR substr(contact_lid, 1, length(?1) + 1) = ?1 || '@'
                   OR contact_pn = ?1 OR substr(contact_pn, 1, length(?1) + 1) = ?1 || '@'
                ORDER BY contact_lid, contact_pn, contact_username, contact_push_name
                """, [.text(bare)]
            ) { row in
                matches.append(
                    LIDMatch(
                        lid: Self.nonEmpty(row.text(0)), phoneNumber: Self.nonEmpty(row.text(1)),
                        displayName: nil, username: Self.nonEmpty(row.text(2)),
                        pushName: Self.nonEmpty(row.text(3)),
                        source: "ExtChatDB.contact_metadata"))
            }
        } catch let failure as SourceError {
            notes.append("ExtChatDB.contact_metadata was not searched: \(failure.message)")
        } catch let failure as ToolError {
            notes.append("ExtChatDB.contact_metadata was not searched: \(failure.message)")
        }
        return (matches, sources, notes)
    }


    public func channels(name: String?, limit: Int, offset: Int) throws
        -> (channels: [Channel], total: Int, source: SourceInfo)
    {
        let (database, info) = try open(
            .extendedChat,
            requires: [
                "channel_metadata": [
                    "channel_metadata_id", "channel_jid", "channel_name", "added_by_lid",
                    "added_by_push_name",
                ]
            ])
        let filter: SQLiteBinding = name.map { .text($0) } ?? .null
        let total = try Self.count(
            database,
            "SELECT count(*) FROM channel_metadata WHERE ?1 IS NULL OR wa_contains(channel_name, ?1)",
            [filter])
        var channels: [Channel] = []
        try database.query(
            """
            SELECT channel_jid, channel_name, added_by_lid, added_by_push_name
            FROM channel_metadata WHERE ?1 IS NULL OR wa_contains(channel_name, ?1)
            ORDER BY channel_name, channel_metadata_id LIMIT ?2 OFFSET ?3
            """, [filter, .int(Int64(limit)), .int(Int64(offset))]
        ) { row in
            channels.append(
                Channel(
                    jid: row.text(0) ?? "", name: Self.nonEmpty(row.text(1)),
                    addedByLID: Self.nonEmpty(row.text(2)),
                    addedByName: Self.nonEmpty(row.text(3))))
        }
        return (channels, total, info)
    }


    private static func count(
        _ database: ReadOnlyDatabase, _ sql: String, _ bindings: [SQLiteBinding] = []
    ) throws -> Int {
        var total = 0
        try database.query(sql, bindings) { row in total = Int(row.int(0)) }
        return total
    }

    private static func bind(_ date: Date?) -> SQLiteBinding {
        date.map { .double($0.timeIntervalSinceReferenceDate) } ?? .null
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text.displaySafe
    }
}
