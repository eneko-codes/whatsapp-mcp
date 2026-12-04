import Foundation

/// The only type that reads the chat store through `--database`. `ContainerDatabases` opens
/// WhatsApp's other databases the same way, live and read-only.
///
/// Everything above the `WhatsAppStore` protocol is driven by a fake in the tests; this
/// file is driven by a fixture database the suite builds in a temporary directory, with
/// invented chats and invented messages. Neither ever opens the owner's store.
///
/// A connection is created per call and closed when the call returns. It costs a file
/// open on a read-only handle — nothing measurable — and buys the absence of shared
/// mutable state, which is what makes `Sendable` here an honest claim rather than an
/// `@unchecked` assertion.
public struct SystemWhatsAppStore: WhatsAppStore {
    private let path: String

    public init(path: String = Configuration.defaultDatabasePath) {
        self.path = path
    }

    /// The tables without which this server cannot answer anything. Checked before any
    /// query runs, because a WhatsApp update that renames one of these should say so rather
    /// than surface as a SQL syntax error nobody can act on.
    static let requiredTables = [
        "ZWACHATSESSION", "ZWAMESSAGE", "ZWAMEDIAITEM", "ZWAGROUPMEMBER",
        "ZWAPROFILEPUSHNAME",
    ]

    /// Tables a WhatsApp version may lack without costing every read. Link previews and
    /// profile pictures are checked at runtime: without `ZWAMESSAGEDATAITEM` its columns are
    /// replaced by `NULL` literals, and without `ZWAPROFILEPICTUREITEM` no picture is
    /// reported. Without `ZWAGROUPINFO`, `whatsapp_get_group` alone refuses to answer.
    /// `whatsapp_status` names any that are missing, so an absent table reads as a feature
    /// that is off rather than as data that does not exist.
    static let optionalTables = ["ZWAMESSAGEDATAITEM", "ZWAPROFILEPICTUREITEM", "ZWAGROUPINFO"]

    // MARK: Availability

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

        // A `-wal` with bytes in it means WhatsApp has written messages the main file does
        // not carry yet. They are read through the log, so this is reported only so the
        // size of the part of the history that has not been checkpointed is visible.
        let walSize =
            (try? FileManager.default.attributesOfItem(atPath: path + "-wal"))?[.size] as? Int64
        var absentOptional: [String] = []
        var chatCount: Int?
        var messageCount: Int?

        // Best effort on purpose: `availability()` reports why the file cannot be read, and
        // these figures only add to a status that already says so.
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

    // MARK: Chats

    public func chats(matching query: ChatQuery) async throws -> ChatPage {
        let database = try open()
        let hidden = try Self.hiddenColumn(database)

        // The filters the caller chose, then the two that hold rows back unless asked. Each
        // held-back count is what the other filters match with only that one flag turned
        // round, so "12 archived chats are not shown" is true on its own.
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

    /// `s.ZHIDDEN` when this WhatsApp version has it, nil when it does not — in which case
    /// the column is replaced by a literal and the flag comes back nil rather than false, so
    /// "this server cannot tell" never reads as "this chat is not hidden".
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

    /// How far ahead of now a session date has to be before it is read as a pin marker
    /// rather than a date. WhatsApp inflates a pinned chat's sort key by whole millennia,
    /// so a year leaves an enormous margin against a machine whose clock is merely wrong.
    private static let pinHorizon: TimeInterval = 365 * 24 * 60 * 60

    private static func chat(from row: ReadOnlyDatabase.Row) -> Chat {
        let jid = row.text(1) ?? ""
        // ZLASTMESSAGEDATE is a sort key first and a date second: WhatsApp adds millennia
        // to it to hold a pinned chat at the top of its own ORDER BY. Reporting it as the
        // moment the last message arrived is how a chat comes back dated the year 9026.
        let sortDate = row.date(6)
        let isPinned = sortDate.map { $0.timeIntervalSinceNow > pinHorizon } ?? false
        return Chat(
            id: row.int(0),
            jid: jid,
            // A chat with no stored name is normal — an unsaved number shows as its JID
            // in WhatsApp too, so showing it here matches what the person sees.
            name: row.text(2) ?? jid,
            kind: ChatKind(sessionTypeCode: Int(row.int(3))),
            isArchived: row.bool(4),
            isHidden: row.isNull(9) ? nil : row.bool(9),
            unreadCount: Int(row.int(5)),
            messageCount: Int(row.int(7)),
            // The message the session points at carries the honest date. Fall back to the
            // session's own only when it is not inflated; a pinned chat whose last message
            // has been deleted has no date to report, and says so by omission.
            lastMessageDate: row.date(8) ?? (isPinned ? nil : sortDate),
            isPinned: isPinned)
    }

    // MARK: Messages

    public func messages(matching query: MessageQuery) async throws -> MessagePage {
        try await page(matching: query, requiringMediaRow: false)
    }

    /// The same rows, narrowed to those that carry a `ZWAMEDIAITEM`. `whatsapp_list_media` differs
    /// from `whatsapp_get_chat` in what it selects, never in how it describes what it found.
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

        // Counted over the same source, so "142 matching" and the rows below it can never
        // disagree — the joins that add a link preview or a media row must not change the
        // arithmetic.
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

        // Loaded once per call rather than joined per row: a mention's JID cannot be joined
        // against at all — it is embedded in ZTEXT, not in any column.
        let profileNames = try Self.profileNames(database)

        var rows: [(Message, Extras)] = []
        try database.query(sql, bindings) { row in
            rows.append(self.message(from: row, profileNames: profileNames))
        }
        return MessagePage(
            rows: try completing(rows, database: database, profileNames: profileNames),
            total: total)
    }

    /// A row's quote and reaction blobs, and what naming the people in them needs, kept
    /// until the page has been read.
    private struct Extras {
        let chatID: Int64
        let chatName: String?
        let chatJID: String?
        let isIndividual: Bool
        let metadata: Data?
        let receipt: Data?
    }

    /// Fills in each message's quote, reactions and sender's profile picture, then finds the
    /// messages they quote.
    ///
    /// A reaction or a quote names its author by address, and in a one-to-one chat that
    /// address may be a LID that no profile row names. If the other party has written in the
    /// same chat from that address it is them, and the chat's name is theirs. Those
    /// addresses are looked up for the one-to-one chats on this page only, never for the
    /// whole message table, and the pictures for the senders on this page only.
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

    /// Looks the quoted messages up in one query for the whole page, scoped to each
    /// message's own chat, and returns the messages with who and where they quoted.
    ///
    /// Done after the page is read rather than in SQL because the quoted id is inside a
    /// blob. A quote whose original is not on this Mac keeps what WhatsApp copied into the
    /// reply.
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

    /// The column list and the FROM/JOIN block, built together so their indices cannot
    /// drift apart.
    ///
    /// A missing optional table is handled by selecting `NULL` in place of its columns
    /// instead of by dropping them, which keeps every index below fixed. The alternative —
    /// a shorter column list — makes each reader's index depend on what the schema happened
    /// to have, which is the kind of thing that fails silently.
    private static func messageShape(_ database: ReadOnlyDatabase) throws
        -> (columns: String, source: String)
    {
        let present = try database.tableNames()
        let hasPreviews = present.contains("ZWAMESSAGEDATAITEM")
        // Quotes and reactions live in blobs that a WhatsApp version may not have: a missing
        // table or column costs those two fields, never the read.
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

        // ZWAMESSAGEDATAITEM holds several rows for one message, one per link in it.
        // Joined on the message alone, a message with several links comes back a dozen
        // times and every count above it is wrong. ZINDEX = 0 is one row per message.
        let previewJoin =
            hasPreviews
            ? "LEFT JOIN ZWAMESSAGEDATAITEM di ON di.ZMESSAGE = m.Z_PK AND di.ZINDEX = 0" : ""

        // One info row per message (ZMESSAGEINFO is the message's own foreign key), so this
        // join cannot repeat a message.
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

    /// The message a row holds, with its quote and reactions still to be named by
    /// `completing`.
    private func message(from row: ReadOnlyDatabase.Row, profileNames: [String: String])
        -> (Message, Extras)
    {
        let typeCode = Int(row.int(10))
        let rawText = row.text(9)

        var text: String?
        var mentions: [Mention] = []
        // A group event's ZTEXT is the subject's JID, and a deleted message's is either
        // empty or a JID too. Neither is anything a reader should see as a message body.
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
            // WhatsApp's own profile name (ZWAPROFILEPUSHNAME) first, never
            // ZWAGROUPMEMBER.ZCONTACTNAME, which comes from the system address book. An
            // empty profile name is emptied to NULL rather than tested for nil. A one-to-one
            // message has no member
            // row at all — there the sender IS the chat — so the absence of that row is
            // what makes the chat's own name the right answer.
            let name =
                row.text(6)
                ?? (memberJID == nil
                    ? (row.text(2) ?? jid) : JIDDisplay.render(jid, profileNames: profileNames))
            sender = Identity(jid: jid, displayName: name)
        }

        // In a one-to-one chat the only other party is the chat itself, and its name is the
        // chat's name; anywhere else an address with no profile name stays an address. The
        // chat's own address is a phone number while the people in it are often written as a
        // LID, so `completing` also recognises the addresses that party has sent from.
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

    /// Decides what a message *is*, once, against the type gates each case documents.
    ///
    /// Order matters and is not arbitrary. An attachment is settled before a link preview
    /// because WhatsApp attaches a preview row to photos too, and a photo with a link in its
    /// caption is a photo. A location and a contact card come first because their columns
    /// are the ones that mean something else entirely on any other type.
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
                    // Gated on the kind, not merely on being non-zero: on a document this
                    // column counts something else entirely — see AttachmentKind.hasDuration.
                    // Zero elsewhere is "not a timed medium", not "a zero-second clip".
                    duration: kind.hasDuration
                        ? row.optionalInt(17).flatMap { $0 > 0 ? Int($0) : nil } : nil,
                    title: row.text(18),
                    author: row.text(25),
                    // A few populated rows hold something that is not a link.
                    remoteURL: remote?.hasPrefix("http") == true ? remote : nil))
        }

        let preview = LinkPreview(url: row.text(26), title: row.text(27), summary: row.text(28))
        if !preview.isEmpty || typeCode == MessageTypeCode.link { return .link(preview) }

        if typeCode == MessageTypeCode.text { return .text }
        return .other(typeCode: typeCode)
    }

    /// For each of `chats`, every address its other party has sent a message from.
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

    /// `ZJID → ZPUSHNAME`, the only working name source for a group sender or a mention's
    /// LID.
    private static func profileNames(_ database: ReadOnlyDatabase) throws -> [String: String] {
        var names: [String: String] = [:]
        // Oldest first, so when a JID has several rows the newest is the one left standing.
        try database.query("SELECT ZJID, ZPUSHNAME FROM ZWAPROFILEPUSHNAME ORDER BY rowid") { row in
            if let jid = row.text(0), let name = row.text(1), !name.isEmpty {
                names[jid] = name
            }
        }
        return names
    }

    /// `ZJID → absolute path` for those of `jids` whose profile picture is on this Mac. Only
    /// the addresses an answer shows are looked up, so the disk is checked for them alone.
    ///
    /// **`ZWAPROFILEPICTUREITEM.ZPATH` is not always a path.** Some rows hold a real
    /// `Media/…` path, others a blob with no path shape at all, others nothing. Handed over
    /// unchecked, the blobs would be reported as files that do not exist. Two gates: the
    /// `Media/` prefix, then the same on-disk check every other path in this server passes.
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
            // Oldest first, so when a JID has several rows the newest is the one kept.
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

    /// WhatsApp stores a media path relative to `Message/` inside its own container, so the
    /// stored `Media/…/file.jpg` resolves against nothing on its own. Derived from the
    /// database's own location rather than hard-coded, so a fixture database in a temporary
    /// directory resolves against that directory instead of the real container.
    private var mediaRoot: URL {
        URL(fileURLWithPath: path)
            .deletingLastPathComponent()
            .appendingPathComponent("Message")
    }

    /// An absolute path, and only when the file is genuinely on disk.
    ///
    /// The contract these tools state is that a path present means the file is on this Mac.
    /// WhatsApp keeps the media row long after it has evicted the file itself — most rows
    /// have no path at all — so the row's existence does not settle it and the check is
    /// what keeps the promise true.
    private func resolvedMediaPath(_ storedPath: String?) -> String? {
        guard let storedPath, !storedPath.isEmpty else { return nil }
        let absolute = mediaRoot.appendingPathComponent(storedPath).path
        // A stored path with `..` in it, or a link that leads out of `Message/`, is not a
        // file this server reports: every media tool opens what this returns.
        return MediaFiles.contained(absolute, in: mediaRoot)?.path
    }

    /// How many values one `IN (…)` list binds. SQLite caps bound variables far above a
    /// page, but a chunk keeps the statement small however the page size is raised.
    private static let boundChunk = 100

    // MARK: Groups

    /// `ZWAGROUPINFO` columns this store knows how to read, when present. Not part of
    /// `requiredTables`: `whatsapp_get_group` is the only tool that needs this table, so a WhatsApp
    /// version that drops or renames it should take down that one tool, not every read this
    /// server does.
    private static let groupInfoColumns = [
        "ZCREATIONDATE", "ZCREATORJID", "ZSUBJECTTIMESTAMP", "ZSUBJECTOWNERJID", "ZPICTUREID",
    ]
    /// `ZFIRSTNAME` is missing from this list on purpose — see `GroupMember` — and so is
    /// `ZCONTACTNAME`, a name from the system address book, which `whatsapp_get_group` says
    /// it never uses.
    private static let groupMemberColumns = ["ZMEMBERJID", "ZISADMIN", "ZISACTIVE"]

    public func group(chatID: Int64) async throws -> Group? {
        let database = try open()
        guard try database.tableNames().contains("ZWAGROUPINFO") else {
            throw ToolError.storeUnavailable(.schemaUnexpected(missingTables: ["ZWAGROUPINFO"]))
        }
        let profileNames = try Self.profileNames(database)

        // Built from whichever of the expected columns this file's ZWAGROUPINFO actually
        // has, rather than assuming all five exist: a column WhatsApp has renamed or
        // dropped should make that one field come back nil, not fail the whole read.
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
        // No row for this chat in a table that otherwise exists: `Dispatch` has already
        // confirmed the chat is a group, so this is unexpected rather than the normal
        // "not a group" case.
        guard hasInfoRow else { return nil }

        // The group's own icon is filed under the group's JID, exactly like a person's.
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

    // MARK: Query building

    /// `ZMESSAGEDATE` is the message's own timestamp and is what WhatsApp orders by. It is
    /// set on every row seen so far, so the fallback below is defensive rather than load-bearing: it costs nothing, and a null slipping through
    /// would otherwise sort a message to one end of the conversation instead of its place
    /// in it.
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
            // Interpolated rather than bound because these are predicates this code
            // produced from a closed enumeration; no caller string reaches the SQL.
            let predicates = query.kinds.map(\.sqlPredicate).joined(separator: " OR ")
            clauses.append("(\(predicates))")
        }
        if query.starredOnly { clauses.append("m.ZSTARRED = 1") }

        return (clauses, bindings)
    }

    private static func whereClause(_ clauses: [String]) -> String {
        clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: "\n  AND ")
    }

    // MARK: Plumbing

    /// One read transaction for the life of the connection, so a page and the count that
    /// describes it come from the same snapshot while WhatsApp keeps writing.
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
    /// The `ZSESSIONTYPE` value this kind is stored as. `.unknown` has no code of its
    /// own — it is what an unrecognised one becomes — so it maps to a value nothing
    /// matches, keeping a filter on it empty rather than accidentally broad.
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
    /// How this kind is recognised in SQL.
    ///
    /// Seven of the nine are a `ZMESSAGETYPE` and nothing else. The two audio kinds share
    /// type 3 and are told apart by `ZMEDIAORIGIN` alone — which is why this is a predicate
    /// rather than a list of type codes, and why the media row has to be in the FROM block
    /// for a kind filter to work at all.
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
