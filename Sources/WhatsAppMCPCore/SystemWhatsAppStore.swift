import Foundation

public struct SystemWhatsAppStore: WhatsAppStore {
    private let path: String

    public init(path: String = Configuration.defaultDatabasePath) {
        self.path = path
    }

    static let requiredTables = [
        "ZWACHATSESSION", "ZWAMESSAGE", "ZWAMEDIAITEM", "ZWAGROUPMEMBER",
        "ZWAPROFILEPUSHNAME",
    ]

    static let optionalTables = ["ZWAMESSAGEDATAITEM", "ZWAPROFILEPICTUREITEM", "ZWAGROUPINFO"]


    public func availability() -> StoreAvailability {
        switch FileAccess.probe(path) {
        case .missing: return .databaseMissing(path: path)
        case .denied: return .accessDenied(path: path)
        case .readable, .other: break
        }
        do {
            let database = try ReadOnlyDatabase(path: path)
            let present = try database.tableNames()
            let missing = Self.requiredTables.filter { !present.contains($0) }
            return missing.isEmpty ? .ready : .schemaUnexpected(missingTables: missing)
        } catch let failure as ReadOnlyDatabase.OpenFailure where failure.isPermissionDenied {
            return .accessDenied(path: path)
        } catch {
            return .databaseUnreadable(path: path, detail: Self.describe(error))
        }
    }

    public func databaseInfo() -> DatabaseInfo {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)

        let walSize =
            (try? FileManager.default.attributesOfItem(atPath: path + "-wal"))?[.size] as? Int64
        var absentOptional: [String] = []
        var chatCount: Int?
        var messageCount: Int?

        if attributes != nil, let database = try? ReadOnlyDatabase(path: path) {
            let present = (try? database.tableNames()) ?? []
            absentOptional = Self.optionalTables.filter { !present.contains($0) }
            if Self.requiredTables.allSatisfy(present.contains) {
                chatCount = try? Self.count(database, "SELECT COUNT(*) FROM ZWACHATSESSION")
                messageCount = try? Self.count(database, "SELECT COUNT(*) FROM ZWAMESSAGE")
            }
        }

        return DatabaseInfo(
            path: path,
            size: attributes?[.size] as? Int64,
            modified: attributes?[.modificationDate] as? Date,
            walBytes: walSize,
            absentOptionalTables: absentOptional,
            chatCount: chatCount,
            messageCount: messageCount)
    }


    public func chats(matching query: ChatQuery) async throws -> ChatPage {
        let database = try open()
        let hidden = try Self.hiddenColumn(database)

        var chosen: [String] = []
        var bindings: [SQLiteBinding] = []
        if let name = query.name {
            chosen.append("wa_contains(COALESCE(s.ZPARTNERNAME, s.ZCONTACTJID), ?)")
            bindings.append(.text(name))
        }
        if !query.kinds.isEmpty {
            let codes = query.kinds.map { String($0.sessionTypeCode) }.joined(separator: ", ")
            chosen.append("s.ZSESSIONTYPE IN (\(codes))")
        }
        let archivedClause = query.includeArchived ? nil : "s.ZARCHIVED = 0"
        let hiddenClause = (!query.includeHidden && hidden != nil) ? "s.ZHIDDEN = 0" : nil
        let clauses = chosen + [archivedClause, hiddenClause].compactMap { $0 }

        func count(_ clauses: [String]) throws -> Int {
            try Self.count(
                database, "SELECT COUNT(*) FROM ZWACHATSESSION s \(Self.whereClause(clauses))",
                bindings)
        }
        let total = try count(clauses)
        let archivedNotShown =
            archivedClause == nil
            ? 0 : try count(chosen + ["s.ZARCHIVED != 0"] + [hiddenClause].compactMap { $0 })
        let hiddenNotShown =
            hiddenClause == nil
            ? 0 : try count(chosen + [archivedClause].compactMap { $0 } + ["s.ZHIDDEN != 0"])

        let sql = """
            \(Self.chatColumns(hidden: hidden))
            \(Self.chatSource)
            \(Self.whereClause(clauses))
            ORDER BY s.ZLASTMESSAGEDATE DESC, s.Z_PK DESC
            LIMIT ? OFFSET ?
            """
        var chats: [Chat] = []
        try database.query(
            sql, bindings + [.int(Int64(query.limit)), .int(Int64(query.offset))]
        ) { row in chats.append(Self.chat(from: row)) }
        return ChatPage(
            rows: chats, total: total, archivedNotShown: archivedNotShown,
            hiddenNotShown: hiddenNotShown)
    }

    public func chat(id: Int64) async throws -> Chat? {
        let database = try open()
        let sql = """
            \(Self.chatColumns(hidden: try Self.hiddenColumn(database)))
            \(Self.chatSource)
            WHERE s.Z_PK = ?
            """
        var found: Chat?
        try database.query(sql, [.int(id)]) { row in found = Self.chat(from: row) }
        return found
    }

    private static func hiddenColumn(_ database: ReadOnlyDatabase) throws -> String? {
        try database.columnNames(of: "ZWACHATSESSION").contains("ZHIDDEN") ? "s.ZHIDDEN" : nil
    }

    private static func chatColumns(hidden: String?) -> String {
        """
        SELECT s.Z_PK, s.ZCONTACTJID, s.ZPARTNERNAME, s.ZSESSIONTYPE, s.ZARCHIVED,
               s.ZUNREADCOUNT, s.ZLASTMESSAGEDATE,
               (SELECT COUNT(*) FROM ZWAMESSAGE m WHERE m.ZCHATSESSION = s.Z_PK),
               COALESCE(lm.ZMESSAGEDATE, lm.ZSENTDATE),
               \(hidden ?? "NULL")
        """
    }

    private static let chatSource = """
        FROM ZWACHATSESSION s
        LEFT JOIN ZWAMESSAGE lm ON lm.Z_PK = s.ZLASTMESSAGE
        """

    private static let pinHorizon: TimeInterval = 365 * 24 * 60 * 60

    private static func chat(from row: ReadOnlyDatabase.Row) -> Chat {
        let jid = row.text(1) ?? ""
        let sortDate = row.date(6)
        let isPinned = sortDate.map { $0.timeIntervalSinceNow > pinHorizon } ?? false
        return Chat(
            id: row.int(0),
            jid: jid,
            name: row.text(2) ?? jid,
            kind: ChatKind(sessionTypeCode: Int(row.int(3))),
            isArchived: row.bool(4),
            isHidden: row.isNull(9) ? nil : row.bool(9),
            unreadCount: Int(row.int(5)),
            messageCount: Int(row.int(7)),
            lastMessageDate: row.date(8) ?? (isPinned ? nil : sortDate),
            isPinned: isPinned)
    }


    public func messages(matching query: MessageQuery) async throws -> MessagePage {
        try await page(matching: query, requiringMediaRow: false)
    }

    public func media(matching query: MessageQuery) async throws -> MessagePage {
        try await page(matching: query, requiringMediaRow: true)
    }

    public func message(id: Int64) async throws -> Message? {
        let database = try open()
        let shape = try Self.messageShape(database)
        let profileNames = try Self.profileNames(database)

        let sql = """
            \(shape.columns)
            \(shape.source)
            WHERE m.Z_PK = ?
            """
        var found: [(Message, Extras)] = []
        try database.query(sql, [.int(id)]) { row in
            found.append(self.message(from: row, profileNames: profileNames))
        }
        return try completing(found, database: database, profileNames: profileNames).first
    }

    private func page(matching query: MessageQuery, requiringMediaRow: Bool) async throws
        -> MessagePage
    {
        let database = try open()
        let shape = try Self.messageShape(database)
        var filter = Self.messageFilter(query)
        if requiringMediaRow { filter.clauses.append("m.ZMEDIAITEM IS NOT NULL") }

        let total = try Self.count(
            database,
            """
            SELECT COUNT(*)
            \(shape.source)
            \(Self.whereClause(filter.clauses))
            """,
            filter.bindings)

        let sql = """
            \(shape.columns)
            \(shape.source)
            \(Self.whereClause(filter.clauses))
            ORDER BY \(Self.messageDate) \(query.newestFirst ? "DESC" : "ASC"),
                     m.Z_PK \(query.newestFirst ? "DESC" : "ASC")
            LIMIT ? OFFSET ?
            """
        var bindings = filter.bindings
        bindings.append(.int(Int64(query.limit)))
        bindings.append(.int(Int64(query.offset)))

        let profileNames = try Self.profileNames(database)

        var rows: [(Message, Extras)] = []
        try database.query(sql, bindings) { row in
            rows.append(self.message(from: row, profileNames: profileNames))
        }
        return MessagePage(
            rows: try completing(rows, database: database, profileNames: profileNames),
            total: total)
    }

    private struct Extras {
        let chatID: Int64
        let chatName: String?
        let chatJID: String?
        let isIndividual: Bool
        let metadata: Data?
        let receipt: Data?
    }

    private func completing(
        _ rows: [(Message, Extras)], database: ReadOnlyDatabase, profileNames: [String: String]
    ) throws -> [Message] {
        let chats = Set(
            rows.map(\.1).filter { $0.isIndividual && ($0.metadata != nil || $0.receipt != nil) }
                .map(\.chatID))
        let partners = try Self.partnerAddresses(database, chats: chats)
        let picturePaths = try profilePicturePaths(
            database, for: Set(rows.compactMap { $0.0.sender?.jid }))
        let messages = rows.map { message, extras in
            func person(_ jid: String) -> Identity {
                let isPartner =
                    extras.isIndividual
                    && (jid == extras.chatJID || partners[extras.chatID]?.contains(jid) == true)
                return Identity(
                    jid: jid,
                    displayName: profileNames[jid].flatMap { $0.isEmpty ? nil : $0 }
                        ?? (isPartner ? extras.chatName : nil)
                        ?? JIDDisplay.render(jid, profileNames: profileNames))
            }
            let quote = MessageExtras.quote(in: extras.metadata).map {
                Quote(stanzaID: $0.stanzaID, author: $0.participant.map(person), text: $0.text)
            }
            return message.replacing(
                sender: message.sender.map {
                    Identity(jid: $0.jid, displayName: $0.displayName, profilePicturePath: picturePaths[$0.jid])
                },
                quote: quote, reactions: MessageExtras.reactions(in: extras.receipt, resolve: person))
        }
        return try resolvingQuotes(messages, database: database)
    }

    private func resolvingQuotes(_ messages: [Message], database: ReadOnlyDatabase) throws
        -> [Message]
    {
        let stanzas = Set(messages.compactMap { $0.quote?.stanzaID })
        guard !stanzas.isEmpty else { return messages }

        var local: [String: (id: Int64, fromMe: Bool)] = [:]
        let ordered = stanzas.sorted()
        for start in stride(from: 0, to: ordered.count, by: Self.boundChunk) {
            let chunk = Array(ordered[start..<min(start + Self.boundChunk, ordered.count)])
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            try database.query(
                "SELECT ZSTANZAID, ZCHATSESSION, Z_PK, ZISFROMME FROM ZWAMESSAGE WHERE ZSTANZAID IN (\(marks))",
                chunk.map { .text($0) }
            ) { row in
                guard let stanza = row.text(0) else { return }
                local["\(row.int(1))|\(stanza)"] = (row.int(2), row.bool(3))
            }
        }
        return messages.map { message in
            guard let quote = message.quote else { return message }
            guard let found = local["\(message.chatID)|\(quote.stanzaID)"] else { return message }
            return message.replacing(
                sender: message.sender,
                quote: Quote(
                    stanzaID: quote.stanzaID, localMessageID: found.id,
                    quotedIsFromMe: found.fromMe, author: quote.author, text: quote.text),
                reactions: message.reactions)
        }
    }

    private static func messageShape(_ database: ReadOnlyDatabase) throws
        -> (columns: String, source: String)
    {
        let present = try database.tableNames()
        let hasPreviews = present.contains("ZWAMESSAGEDATAITEM")
        let hasMetadata = try database.columnNames(of: "ZWAMEDIAITEM").contains("ZMETADATA")
        let hasReceipts =
            try present.contains("ZWAMESSAGEINFO")
            && database.columnNames(of: "ZWAMESSAGE").contains("ZMESSAGEINFO")
            && database.columnNames(of: "ZWAMESSAGEINFO").contains("ZRECEIPTINFO")

        let columns = """
            -- ZPUSHNAME is deliberately not selected. Its name suggests the name a sender
            -- chose for themselves; this schema stores WhatsApp's own binary payload there,
            -- and most rows are base64 rather than text. Reading it yields a display name like
            -- "Qk3xT7vR8DA=". ZWAPROFILEPUSHNAME is the name source instead.
            SELECT m.Z_PK, m.ZCHATSESSION, COALESCE(s.ZPARTNERNAME, s.ZCONTACTJID),
                   \(messageDate), m.ZSENTDATE, m.ZISFROMME,
                   NULLIF(pn.ZPUSHNAME, ''),
                   gm.ZMEMBERJID, m.ZFROMJID, m.ZTEXT, m.ZMESSAGETYPE, m.ZSTARRED,
                   m.ZGROUPEVENTTYPE, m.ZMESSAGESTATUS, m.ZMESSAGEERRORSTATUS,
                   mi.ZMEDIALOCALPATH, mi.ZFILESIZE, mi.ZMOVIEDURATION, mi.ZTITLE,
                   mi.ZLATITUDE, mi.ZLONGITUDE, mi.ZVCARDNAME, mi.ZVCARDSTRING,
                   mi.ZMEDIAORIGIN, mi.ZMEDIAURL, mi.ZAUTHORNAME,
                   \(hasPreviews ? "di.ZCONTENT1, di.ZTITLE, di.ZSUMMARY" : "NULL, NULL, NULL"),
                   \(hasMetadata ? "mi.ZMETADATA" : "NULL"),
                   \(hasReceipts ? "inf.ZRECEIPTINFO" : "NULL"),
                   s.ZSESSIONTYPE, s.ZCONTACTJID
            """

        let previewJoin =
            hasPreviews
            ? "LEFT JOIN ZWAMESSAGEDATAITEM di ON di.ZMESSAGE = m.Z_PK AND di.ZINDEX = 0" : ""

        let receiptJoin =
            hasReceipts ? "LEFT JOIN ZWAMESSAGEINFO inf ON inf.Z_PK = m.ZMESSAGEINFO" : ""

        let source = """
            FROM ZWAMESSAGE m
            JOIN ZWACHATSESSION s ON s.Z_PK = m.ZCHATSESSION
            LEFT JOIN ZWAGROUPMEMBER gm ON gm.Z_PK = m.ZGROUPMEMBER
            -- One row per JID. Core Data enforces no uniqueness on ZJID, and a second row for
            -- the same JID would repeat every message of that sender (and inflate the counts
            -- above them). The newest row with a name, by rowid, wins — the same one
            -- `profileNames` keeps — so a name never differs from one tool to the next.
            LEFT JOIN (SELECT ZJID, ZPUSHNAME, MAX(rowid) FROM ZWAPROFILEPUSHNAME
                       WHERE ZPUSHNAME IS NOT NULL AND ZPUSHNAME <> '' GROUP BY ZJID) pn
                ON pn.ZJID = gm.ZMEMBERJID
            LEFT JOIN ZWAMEDIAITEM mi ON mi.Z_PK = m.ZMEDIAITEM
            \(previewJoin)
            \(receiptJoin)
            """

        return (columns, source)
    }

    private func message(from row: ReadOnlyDatabase.Row, profileNames: [String: String])
        -> (Message, Extras)
    {
        let typeCode = Int(row.int(10))
        let rawText = row.text(9)

        var text: String?
        var mentions: [Mention] = []
        if !MessageTypeCode.groupEventCodes.contains(typeCode),
            typeCode != MessageTypeCode.deletedForEveryone,
            let rawText
        {
            let resolved = JIDDisplay.mentions(in: rawText, profileNames: profileNames)
            text = resolved.text
            mentions = resolved.mentions
        }

        let memberJID = row.text(7)
        let fromJID = row.text(8)
        var sender: Identity?
        if let jid = memberJID ?? fromJID {
            let name =
                row.text(6)
                ?? (memberJID == nil
                    ? (row.text(2) ?? jid) : JIDDisplay.render(jid, profileNames: profileNames))
            sender = Identity(jid: jid, displayName: name)
        }

        let extras = Extras(
            chatID: row.int(1), chatName: row.text(2), chatJID: row.text(32),
            isIndividual: row.optionalInt(31) == 0, metadata: row.data(29),
            receipt: row.data(30))

        let message = Message(
            id: row.int(0),
            chatID: row.int(1),
            chatName: row.text(2) ?? "",
            date: row.date(3) ?? Date(timeIntervalSinceReferenceDate: 0),
            sentDate: row.date(4),
            isFromMe: row.bool(5),
            sender: sender,
            isStarred: row.bool(11),
            delivery: DeliveryState(
                rawCode: Int(row.int(13)), errorCode: row.optionalInt(14).map(Int.init)),
            body: body(
                from: row, typeCode: typeCode, rawText: rawText, profileNames: profileNames),
            text: text,
            mentions: mentions)
        return (message, extras)
    }

    private func body(
        from row: ReadOnlyDatabase.Row, typeCode: Int, rawText: String?,
        profileNames: [String: String]
    ) -> MessageBody {
        if typeCode == MessageTypeCode.deletedForEveryone { return .deletedForEveryone }

        if MessageTypeCode.groupEventCodes.contains(typeCode) {
            let actor = JIDDisplay.identity(row.text(8) ?? "", profileNames: profileNames)
            let subject = rawText.flatMap { candidate -> Identity? in
                guard candidate.contains("@") else { return nil }
                return JIDDisplay.identity(candidate, profileNames: profileNames)
            }
            return .groupEvent(
                GroupEvent(
                    code: row.optionalInt(12).map(Int.init), actor: actor, subject: subject))
        }

        if let coordinates = Coordinates(
            latitude: row.optionalDouble(19), longitude: row.optionalDouble(20),
            typeCode: typeCode)
        {
            return .location(coordinates)
        }

        if let card = ContactCard(
            name: row.text(21), vcard: row.text(22), typeCode: typeCode)
        {
            return .contactCard(card)
        }

        let mediaOrigin = row.optionalInt(23).map(Int.init)
        if let kind = AttachmentKind(typeCode: typeCode, mediaOrigin: mediaOrigin) {
            let remote = row.text(24)
            return .attachment(
                Attachment(
                    kind: kind,
                    localPath: resolvedMediaPath(row.text(15)),
                    fileSize: row.optionalInt(16),
                    duration: kind.hasDuration
                        ? row.optionalInt(17).flatMap { $0 > 0 ? Int($0) : nil } : nil,
                    title: row.text(18),
                    author: row.text(25),
                    remoteURL: remote?.hasPrefix("http") == true ? remote : nil))
        }

        let preview = LinkPreview(url: row.text(26), title: row.text(27), summary: row.text(28))
        if !preview.isEmpty || typeCode == MessageTypeCode.link { return .link(preview) }

        if typeCode == MessageTypeCode.text { return .text }
        return .other(typeCode: typeCode)
    }

    private static func partnerAddresses(_ database: ReadOnlyDatabase, chats: Set<Int64>) throws
        -> [Int64: Set<String>]
    {
        var partners: [Int64: Set<String>] = [:]
        let ordered = chats.sorted()
        for start in stride(from: 0, to: ordered.count, by: boundChunk) {
            let chunk = Array(ordered[start..<min(start + boundChunk, ordered.count)])
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            try database.query(
                """
                SELECT DISTINCT ZCHATSESSION, ZFROMJID FROM ZWAMESSAGE
                WHERE ZCHATSESSION IN (\(marks)) AND ZISFROMME = 0 AND ZFROMJID IS NOT NULL
                """, chunk.map { .int($0) }
            ) { row in
                if let jid = row.text(1) { partners[row.int(0), default: []].insert(jid) }
            }
        }
        return partners
    }

    private static func profileNames(_ database: ReadOnlyDatabase) throws -> [String: String] {
        var names: [String: String] = [:]
        try database.query("SELECT ZJID, ZPUSHNAME FROM ZWAPROFILEPUSHNAME ORDER BY rowid") { row in
            if let jid = row.text(0), let name = row.text(1), !name.isEmpty {
                names[jid] = name
            }
        }
        return names
    }

    private func profilePicturePaths(_ database: ReadOnlyDatabase, for jids: Set<String>) throws
        -> [String: String]
    {
        guard !jids.isEmpty, try database.tableNames().contains("ZWAPROFILEPICTUREITEM") else {
            return [:]
        }
        var paths: [String: String] = [:]
        let ordered = jids.sorted()
        for start in stride(from: 0, to: ordered.count, by: Self.boundChunk) {
            let chunk = Array(ordered[start..<min(start + Self.boundChunk, ordered.count)])
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            try database.query(
                "SELECT ZJID, ZPATH FROM ZWAPROFILEPICTUREITEM WHERE ZJID IN (\(marks)) ORDER BY rowid",
                chunk.map { .text($0) }
            ) { row in
                guard let jid = row.text(0), let stored = row.text(1),
                    stored.hasPrefix("Media/"), let resolved = resolvedMediaPath(stored)
                else { return }
                paths[jid] = resolved
            }
        }
        return paths
    }

    private var mediaRoot: URL {
        URL(fileURLWithPath: path)
            .deletingLastPathComponent()
            .appendingPathComponent("Message")
    }

    private func resolvedMediaPath(_ storedPath: String?) -> String? {
        guard let storedPath, !storedPath.isEmpty else { return nil }
        let absolute = mediaRoot.appendingPathComponent(storedPath).path
        return MediaFiles.contained(absolute, in: mediaRoot.appendingPathComponent("Media"))?.path
    }

    private static let boundChunk = 100


    private static let groupInfoColumns = [
        "ZCREATIONDATE", "ZCREATORJID", "ZSUBJECTTIMESTAMP", "ZSUBJECTOWNERJID", "ZPICTUREID",
    ]
    private static let groupMemberColumns = ["ZMEMBERJID", "ZISADMIN", "ZISACTIVE"]

    public func group(chatID: Int64) async throws -> Group? {
        let database = try open()
        guard try database.tableNames().contains("ZWAGROUPINFO") else {
            throw ToolError.storeUnavailable(.schemaUnexpected(missingTables: ["ZWAGROUPINFO"]))
        }
        let profileNames = try Self.profileNames(database)

        let infoColumns = try database.columnNames(of: "ZWAGROUPINFO")
        let presentInfo = Self.groupInfoColumns.filter { infoColumns.contains($0) }

        var creationDate: Date?
        var creatorJID: String?
        var subjectDate: Date?
        var subjectOwnerJID: String?
        var pictureID: String?
        var hasInfoRow = false

        if !presentInfo.isEmpty {
            let sql =
                "SELECT \(presentInfo.joined(separator: ", ")) FROM ZWAGROUPINFO WHERE ZCHATSESSION = ?"
            try database.query(sql, [.int(chatID)]) { row in
                hasInfoRow = true
                for (offset, column) in presentInfo.enumerated() {
                    let index = Int32(offset)
                    switch column {
                    case "ZCREATIONDATE": creationDate = row.date(index)
                    case "ZCREATORJID": creatorJID = row.text(index)
                    case "ZSUBJECTTIMESTAMP": subjectDate = row.date(index)
                    case "ZSUBJECTOWNERJID": subjectOwnerJID = row.text(index)
                    case "ZPICTUREID": pictureID = row.text(index)
                    default: break
                    }
                }
            }
        }
        guard hasInfoRow else { return nil }

        var groupJID: String?
        try database.query(
            "SELECT ZCONTACTJID FROM ZWACHATSESSION WHERE Z_PK = ?", [.int(chatID)]
        ) { row in groupJID = row.text(0) }

        let memberColumns = try database.columnNames(of: "ZWAGROUPMEMBER")
        let presentMembers = Self.groupMemberColumns.filter { memberColumns.contains($0) }
        var members: [GroupMember] = []
        if presentMembers.contains("ZMEMBERJID") {
            let sql =
                "SELECT \(presentMembers.joined(separator: ", ")) FROM ZWAGROUPMEMBER WHERE ZCHATSESSION = ? ORDER BY Z_PK"
            try database.query(sql, [.int(chatID)]) { row in
                var jid: String?
                var isAdmin: Bool?
                var isActive: Bool?
                for (offset, column) in presentMembers.enumerated() {
                    let index = Int32(offset)
                    switch column {
                    case "ZMEMBERJID": jid = row.text(index)
                    case "ZISADMIN": isAdmin = row.isNull(index) ? nil : row.bool(index)
                    case "ZISACTIVE": isActive = row.isNull(index) ? nil : row.bool(index)
                    default: break
                    }
                }
                guard let jid else { return }
                members.append(
                    GroupMember(
                        identity: JIDDisplay.identity(jid, profileNames: profileNames),
                        isAdmin: isAdmin, isActive: isActive))
            }
        }

        return Group(
            creationDate: creationDate,
            creator: creatorJID.map { JIDDisplay.identity($0, profileNames: profileNames) },
            subjectChangedDate: subjectDate,
            subjectChangedBy: subjectOwnerJID.map {
                JIDDisplay.identity($0, profileNames: profileNames)
            },
            pictureID: pictureID,
            picturePath: try groupJID.flatMap {
                try profilePicturePaths(database, for: [$0])[$0]
            },
            members: members)
    }


    private static let messageDate = "COALESCE(m.ZMESSAGEDATE, m.ZSENTDATE, 0)"

    private static func messageFilter(_ query: MessageQuery)
        -> (clauses: [String], bindings: [SQLiteBinding])
    {
        var clauses: [String] = []
        var bindings: [SQLiteBinding] = []

        if let chatID = query.chatID {
            clauses.append("m.ZCHATSESSION = ?")
            bindings.append(.int(chatID))
        }
        if let text = query.text {
            clauses.append("wa_contains(m.ZTEXT, ?)")
            bindings.append(.text(text))
        }
        if let from = query.from {
            clauses.append("\(messageDate) >= ?")
            bindings.append(.double(from.timeIntervalSinceReferenceDate))
        }
        if let before = query.before {
            clauses.append("\(messageDate) < ?")
            bindings.append(.double(before.timeIntervalSinceReferenceDate))
        }
        if let fromMe = query.fromMe {
            clauses.append("m.ZISFROMME = ?")
            bindings.append(.int(fromMe ? 1 : 0))
        }
        if !query.kinds.isEmpty {
            let predicates = query.kinds.map(\.sqlPredicate).joined(separator: " OR ")
            clauses.append("(\(predicates))")
        }
        if query.starredOnly { clauses.append("m.ZSTARRED = 1") }

        return (clauses, bindings)
    }

    private static func whereClause(_ clauses: [String]) -> String {
        clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: "\n  AND ")
    }


    private func open() throws -> ReadOnlyDatabase {
        do {
            return try ReadOnlyDatabase(path: path, readTransaction: true)
        } catch {
            if let failure = error as? ReadOnlyDatabase.OpenFailure, failure.isPermissionDenied {
                throw ToolError.storeUnavailable(.accessDenied(path: path))
            }
            guard FileManager.default.fileExists(atPath: path) else {
                throw ToolError.storeUnavailable(.databaseMissing(path: path))
            }
            throw ToolError.storeUnavailable(
                .databaseUnreadable(path: path, detail: Self.describe(error)))
        }
    }

    private static func count(
        _ database: ReadOnlyDatabase, _ sql: String, _ bindings: [SQLiteBinding] = []
    ) throws -> Int {
        var total = 0
        try database.query(sql, bindings) { row in total = Int(row.int(0)) }
        return total
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case let failure as ReadOnlyDatabase.OpenFailure: return failure.detail
        case let failure as ReadOnlyDatabase.QueryFailure: return failure.detail
        default: return error.localizedDescription
        }
    }
}

extension ChatKind {
    var sessionTypeCode: Int {
        switch self {
        case .individual: return 0
        case .group: return 1
        case .broadcast: return 2
        case .status: return 3
        case .unknown: return -1
        }
    }
}

extension MediaKind {
    var sqlPredicate: String {
        switch self {
        case .photo: return "m.ZMESSAGETYPE = \(MessageTypeCode.image)"
        case .video: return "m.ZMESSAGETYPE = \(MessageTypeCode.video)"
        case .gif: return "m.ZMESSAGETYPE = \(MessageTypeCode.gif)"
        case .sticker: return "m.ZMESSAGETYPE = \(MessageTypeCode.sticker)"
        case .document: return "m.ZMESSAGETYPE = \(MessageTypeCode.document)"
        case .location: return "m.ZMESSAGETYPE = \(MessageTypeCode.location)"
        case .contactCard: return "m.ZMESSAGETYPE = \(MessageTypeCode.contact)"
        case .voiceNote:
            return "(m.ZMESSAGETYPE = \(MessageTypeCode.audio) AND mi.ZMEDIAORIGIN = 1)"
        case .audioFile:
            return
                "(m.ZMESSAGETYPE = \(MessageTypeCode.audio) AND (mi.ZMEDIAORIGIN IS NULL OR mi.ZMEDIAORIGIN <> 1))"
        }
    }
}
