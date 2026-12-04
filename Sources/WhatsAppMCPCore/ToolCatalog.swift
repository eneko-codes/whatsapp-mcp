import Foundation

/// The catalogue is the authorisation surface: a tool that is not listed here cannot be
/// called, and the name it is listed under is the label on the permission switch in
/// Claude Desktop.
///
/// One tool per thing this database holds — chats, messages, one message, groups,
/// attachments — rather than one per query somebody happened to need. Every tool reads: this server never
/// changes WhatsApp and never sends anything anywhere, and keeps nothing: the only file any
/// tool makes is a scratch directory for audio conversion, deleted when the call ends (see
/// CLAUDE.md). A tool that changed WhatsApp, sent anything or stored a result would be the
/// first, and must not be added.
public enum ToolCatalog {

    public static let statusName = "whatsapp_status"
    public static let chatsName = "whatsapp_list_chats"
    public static let chatGetName = "whatsapp_get_chat"
    public static let searchName = "whatsapp_search"
    public static let messageGetName = "whatsapp_get_message"
    public static let groupGetName = "whatsapp_get_group"
    public static let mediaName = "whatsapp_list_media"
    public static let mediaGetName = "whatsapp_get_media"
    public static let mediaViewName = "whatsapp_view_media"
    public static let audioTranscribeName = "whatsapp_transcribe_audio"
    public static let callsName = "whatsapp_list_calls"
    public static let locationSharingName = "whatsapp_list_location_sharing"
    public static let labelsName = "whatsapp_list_labels"
    public static let addressBookName = "whatsapp_list_address_book"
    public static let lidLookupName = "whatsapp_lookup_lid"
    public static let channelsName = "whatsapp_list_channels"
    public static let dbTablesName = "whatsapp_list_db_tables"
    public static let dbSchemaName = "whatsapp_get_db_schema"
    public static let dbQueryName = "whatsapp_query_db"

    public static func all() -> [Tool] {
        [status, chats, chatGet, search, messageGet, groupGet, media, mediaGet, mediaView, audioTranscribe, calls, locationSharing, labels, addressBook, lidLookup, channels, dbTables, dbSchema, dbQuery]
    }

    // MARK: Schema helpers

    private static func object(properties: [String: Value], required: [String] = []) -> Value {
        var schema: [String: Value] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        schema["additionalProperties"] = .bool(false)
        return .object(schema)
    }

    /// Every `type` here is a single string, never `["string", "null"]`. Claude Desktop's
    /// schema sanitiser drops a property outright when its `type` is a union and hands
    /// the model a bare `{}` in its place; an array argument is then serialised to a
    /// string and rejected on arrival. `schemasDeclareScalarTypes` walks the whole
    /// catalogue and fails if one ever creeps back in.
    private static func string(_ description: String) -> Value {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func boolean(_ description: String) -> Value {
        .object(["type": .string("boolean"), "description": .string(description)])
    }

    /// `default` is omitted unless one is given, because a declared default is a value the
    /// client may materialise. On a field whose description says "omit for every chat",
    /// declaring `default: 1` quietly scopes every call to chat 1 — the schema and the
    /// description would be saying opposite things, and the schema wins.
    private static func integer(
        _ description: String, minimum: Int, maximum: Int, default def: Int? = nil
    ) -> Value {
        var schema: [String: Value] = [
            "type": .string("integer"), "description": .string(description),
            "minimum": .int(minimum), "maximum": .int(maximum),
        ]
        if let def { schema["default"] = .int(def) }
        return .object(schema)
    }

    private static func stringArray(_ description: String) -> Value {
        .object([
            "type": .string("array"),
            "items": .object(["type": .string("string")]),
            "description": .string(description),
        ])
    }

    private static let dateHelp = """
        Accepts 2026-08-12 (a whole day), 2026-08-12T09:00 (local time), or \
        2026-08-12T09:00:00+02:00 (explicit offset).
        """

    /// An id: its range is stated so a client can refuse what the server would refuse.
    private static func identifier(
        _ description: String, range: ClosedRange<Int> = Configuration.identifierRange
    ) -> Value {
        integer(description, minimum: range.lowerBound, maximum: range.upperBound)
    }

    private static func limit(_ things: String, range: ClosedRange<Int>, default def: Int) -> Value {
        integer(
            "Maximum number of \(things) in one page.", minimum: range.lowerBound,
            maximum: range.upperBound, default: def)
    }

    private static let offset: Value = integer(
        """
        Number of rows to skip. A result that does not hold every row says, in its first \
        lines, the offset to pass for the next page.
        """, minimum: Configuration.offsetRange.lowerBound,
        maximum: Configuration.offsetRange.upperBound, default: 0)

    private static let characterOffset: Value = integer(
        """
        Number of characters to skip. A result that does not hold the whole text says, in \
        its first lines, the character_offset to pass for the rest.
        """, minimum: Configuration.offsetRange.lowerBound,
        maximum: Configuration.offsetRange.upperBound, default: 0)

    private static let maxCharacters: Value = integer(
        "Maximum number of characters of the text in one window.",
        minimum: Configuration.maxCharactersRange.lowerBound,
        maximum: Configuration.maxCharactersRange.upperBound,
        default: Configuration.defaultMaxCharacters)

    private static let orderProperty: Value = .object([
        "type": .string("string"),
        "enum": .array([.string("newest"), .string("oldest")]),
        "default": .string("newest"),
        "description": .string(
            "Sort direction by date, ties by id. Defaults to newest first, which is how a conversation is read."
        ),
    ])

    private static let fromDate: Value = string(
        "Only from this moment on, inclusive. Alone, it runs to the newest. \(dateHelp)")
    private static let toDate: Value = string(
        "Only up to this moment, inclusive at the precision written: a day includes the whole "
            + "day, a minute the whole minute. Alone, it runs from the oldest. \(dateHelp)")

    private static let mediaKindList = MediaKind.allCases.map(\.rawValue).joined(separator: ", ")

    private static let readOnly = Tool.Annotations(
        readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)

    // MARK: Reads

    static let status = Tool(
        name: statusName,
        title: "WhatsApp reachability",
        description: """
            Checks whether WhatsApp's local database can be read. It reads no messages.

            Returns whether it can be read, how much is in it, what WhatsApp does not store locally at all, and exactly what to do about anything missing.
            """,
        inputSchema: object(properties: [:]),
        annotations: readOnly)

    static let chats = Tool(
        name: chatsName,
        title: "List chats",
        description: """
            Lists conversations. Archived and hidden chats are listed only with 'include_archived' or 'include_hidden'. A chat's id is a row number of a local database and cannot be guessed or rebuilt.

            Returns \(Configuration.defaultLimit) chats to a page, latest activity first with pinned chats on top, as in WhatsApp, each with its id, kind, unread count, how many messages are stored and when the last one arrived, and how many chats were not listed.
            """,
        inputSchema: object(properties: [
            "name": string("Optional text to match against the chat name. Ignores case and accents."),
            "kinds": stringArray(
                "Optional kinds to include: "
                    + ChatKind.allCases.filter { $0 != .unknown }.map(\.rawValue)
                    .joined(separator: ", ")
                    + ". Omit for all of them."),
            "include_archived": boolean("Include archived chats. Defaults to false."),
            "include_hidden": boolean(
                "Include chats WhatsApp flags as hidden. Defaults to false. What WhatsApp's "
                    + "own interface calls this state is not established — the flag is "
                    + "reported as it is stored."),
            "limit": limit("chats", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly)

    static let chatGet = Tool(
        name: chatGetName,
        title: "Read one chat",
        description: """
            Reads the messages of one chat; 'from_date' and 'to_date' bound them by date.

            Returns \(Configuration.defaultMessageLimit) messages to a page, newest first unless told otherwise, one line each with the message id, its timestamp, who sent it and what the message is: text, a photo, a voice note with its length, a sticker, a shared location with its coordinates, a link with its preview, a group event, or a message deleted for everyone. A message's text is cut to \(Configuration.textWidth) characters.
            """,
        inputSchema: object(
            properties: [
                "chat_id": identifier("Chat id from whatsapp_list_chats."),
                "from_date": fromDate,
                "to_date": toDate,
                "from_me": boolean(
                    "true for only your own messages, false for only theirs. Omit for both."),
                "starred_only": boolean("Only messages starred in WhatsApp. Defaults to false."),
                "order": orderProperty,
                "limit": limit(
                    "messages", range: Configuration.messageLimitRange,
                    default: Configuration.defaultMessageLimit),
                "offset": offset,
            ],
            required: ["chat_id"]),
        annotations: readOnly)

    static let search = Tool(
        name: searchName,
        title: "Search messages",
        description: """
            Finds the messages whose text contains a phrase, across every chat or within one, ignoring case and accents, so "angel" finds "Ángel". Only text is searched: a photo, a sticker or a voice note with no caption has none. With starred_only=true the phrase can be left out, which lists every starred message of every chat; WhatsApp stores only that a message is starred, not who starred it or when.

            Returns \(Configuration.defaultMessageLimit) messages to a page, newest first unless told otherwise, laid out as whatsapp_get_chat lays them out, with the chat named on each line. A message's text is cut to \(Configuration.textWidth) characters.
            """,
        inputSchema: object(
            properties: [
                "query": string(
                    "Text to find inside a message. May be omitted only with starred_only=true."),
                "chat_id": identifier("Optional chat id from whatsapp_list_chats. Omit to search every chat."),
                "from_date": fromDate,
                "to_date": toDate,
                "from_me": boolean(
                    "true for only your own messages, false for only theirs. Omit for both."),
                "starred_only": boolean("Only messages starred in WhatsApp. Defaults to false."),
                "order": orderProperty,
                "limit": limit(
                    "messages", range: Configuration.messageLimitRange,
                    default: Configuration.defaultMessageLimit),
                "offset": offset,
            ],
            required: []),
        annotations: readOnly)

    static let messageGet = Tool(
        name: messageGetName,
        title: "Read one message",
        description: """
            Reads everything this database holds about one message.

            Returns, in a window of \(Configuration.defaultMaxCharacters) characters, its whole text with every mention resolved and listed, who sent it and their WhatsApp address, both timestamps, whether it is starred, an attachment's file path, size, length, author and WhatsApp server URL, a shared contact's full vCard, a link preview's title and summary, a group event's actor and subject, the message it replies to with the quoted words, who reacted with which emoji and when, and the raw delivery and error codes. The delivery code is the number WhatsApp stored: which code means sent, delivered or read is not established.
            """,
        inputSchema: object(
            properties: [
                "message_id": identifier(
                    "Message id — the first column of a whatsapp_get_chat, whatsapp_search or whatsapp_list_media line."),
                "character_offset": characterOffset,
                "max_characters": maxCharacters,
            ],
            required: ["message_id"]),
        annotations: readOnly)

    static let media = Tool(
        name: mediaName,
        title: "List attachments",
        description: """
            Lists what was shared rather than said: photos, videos, GIFs, stickers, voice notes, audio files, documents, shared locations and shared contact cards. Voice notes and audio files are separate kinds. It never opens a file.

            Returns \(Configuration.defaultMessageLimit) items to a page, newest first unless told otherwise, each with the id of its message and the file's path on this Mac when the file is here; a location comes with its coordinates and a contact card with the name on it. A missing path means the file is not on this Mac, because WhatsApp does not keep every file locally for ever, not that the message is gone. A message's text is cut to \(Configuration.textWidth) characters.
            """,
        inputSchema: object(properties: [
            "chat_id": identifier("Optional chat id from whatsapp_list_chats. Omit for every chat."),
            "kinds": stringArray(
                "Optional kinds to include: \(mediaKindList). Omit for all of them."),
            "from_date": fromDate,
            "to_date": toDate,
            "from_me": boolean(
                "true for only your own attachments, false for only theirs. Omit for both."),
            "order": orderProperty,
            "limit": limit(
                "attachments", range: Configuration.messageLimitRange,
                default: Configuration.defaultMessageLimit),
            "offset": offset,
        ]),
        annotations: readOnly)

    static let groupGet = Tool(
        name: groupGetName,
        title: "Read one group",
        description: """
            Reads what this server can read about one group chat. The member table is not a snapshot of who is in the group today: it keeps rows flagged inactive, so somebody who has left most likely still appears, marked inactive, and the database does not state what inactive means. A name is WhatsApp's own profile name first, a phone number for a plain phone address, and otherwise the address unchanged, never a name from the system address book.

            Returns when the group was created and by whom, when its name was last changed and by whom, and \(Configuration.defaultLimit) member rows to a page, by address, each with its WhatsApp address, resolved name and admin flag.

            Refuses a chat that is not a group.
            """,
        inputSchema: object(
            properties: [
                "chat_id": identifier("Group chat id from whatsapp_list_chats."),
                "limit": limit("members", range: Configuration.limitRange, default: Configuration.defaultLimit),
                "offset": offset,
            ],
            required: ["chat_id"]),
        annotations: readOnly)

    // MARK: Opening attachments

    static let mediaGet = Tool(
        name: mediaGetName,
        title: "Describe an attachment file",
        description: """
            Reads the facts about the file behind one attachment. It opens the file only to hash it.

            Returns its real path under WhatsApp's Message folder, MIME type, exact size and SHA-256, and the chat, sender and date of the message it belongs to, with its caption cut to \(Configuration.textWidth) characters. When WhatsApp has evicted the file and kept the row, it says that the file is not on this Mac.
            """,
        inputSchema: object(
            properties: [
                "message_id": identifier("Message id of the attachment, from whatsapp_list_media or whatsapp_get_chat.")
            ], required: ["message_id"]),
        annotations: readOnly)

    static let mediaView = Tool(
        name: mediaViewName,
        title: "View an attachment",
        description: """
            Shows what is inside one attachment that is under WhatsApp's Message folder on this Mac. The file is only read, and nothing is kept. A voice note or an audio file is not played.

            Returns a photo, a sticker or a GIF as one image of at most \(Configuration.imageSide) pixels on its longest side; a video as \(Configuration.defaultFrames) evenly spaced still frames ('frames', up to \(Configuration.frameRange.upperBound)) and, with a 'language', also as a transcript; a PDF or a text document as its text, in a window of \(Configuration.defaultMaxCharacters) characters, for a PDF from the pages that 'first_page' and 'last_page' choose (numbered from one, both included; every page unless given). A scanned PDF is reported as having no text layer, and an evicted file as not being on this Mac.
            """,
        inputSchema: object(
            properties: [
                "message_id": identifier("Message id of the attachment, from whatsapp_list_media or whatsapp_get_chat."),
                "frames": integer(
                    "For a video: how many still frames to return.",
                    minimum: Configuration.frameRange.lowerBound,
                    maximum: Configuration.frameRange.upperBound, default: Configuration.defaultFrames),
                "language": string(
                    "For a video: the language spoken, a full tag such as es-ES. Without it the "
                        + "frames come back with no transcript."),
                "first_page": integer(
                    "For a PDF: the first page to read, numbered from one.",
                    minimum: Configuration.pageNumberRange.lowerBound,
                    maximum: Configuration.pageNumberRange.upperBound, default: 1),
                "last_page": integer(
                    "For a PDF: the last page to read, included. Past the end means the last page. "
                        + "Omit for every page from first_page on.",
                    minimum: Configuration.pageNumberRange.lowerBound,
                    maximum: Configuration.pageNumberRange.upperBound),
                "character_offset": characterOffset,
                "max_characters": maxCharacters,
            ], required: ["message_id"]),
        annotations: readOnly)

    static let audioTranscribe = Tool(
        name: audioTranscribeName,
        title: "Transcribe audio",
        description: """
            Turns one voice note, one audio file or the sound of one video into text with the speech recognition built into macOS, entirely on this Mac: nothing is sent anywhere and no language model is downloaded. The recording is given by 'message_id' or by a 'path' under WhatsApp's Message folder, one of them. 'language' is required as a full tag (es-ES, en-US), because macOS cannot detect the language. Nothing is stored, so every call recognises the whole recording again. On macOS 27 voice notes, MP3 and M4A open directly; a video's sound track, other containers and possibly voice notes on older macOS need ffmpeg installed.

            Returns one timed line per segment, in a window of \(Configuration.defaultMaxCharacters) characters. It is an automatic transcription and can contain errors.

            Refuses a bare "es" or "en" when several regional models exist; an unsupported language, answering with the list the engine offers (Basque and Catalan were not in it when this was written); and a recording too long to recognise within \(Int(Configuration.callTimeout.components.seconds)) seconds.
            """,
        inputSchema: object(properties: [
            "message_id": identifier("Message id of a voice note, audio file or video, from whatsapp_list_media."),
            "path": string("Alternatively, a file path under WhatsApp's Message folder."),
            "language": string(
                "Language spoken in the audio, a full BCP-47 tag such as es-ES or en-US."),
            "character_offset": characterOffset,
            "max_characters": maxCharacters,
        ], required: ["language"]),
        annotations: readOnly)

    // MARK: Beyond the chat store

    private static let liveReadNote = """
        Read live from the database, through WhatsApp's write-ahead log; the answer says \
        which database and when.
        """

    static let calls = Tool(
        name: callsName,
        title: "List calls",
        description: """
            Lists the voice and video calls of WhatsApp's call history; 'from_date' and 'to_date' narrow them by date. \(liveReadNote)

            Returns \(Configuration.defaultLimit) calls to a page, newest first unless told otherwise, each with when, how long, incoming or outgoing, missed or not, video or voice, the group when it was a group call, and the participants' addresses, cut to \(Configuration.participantsWidth) characters. The outcome is the number WhatsApp stored: which number means answered, declined or failed is not established.
            """,
        inputSchema: object(properties: [
            "from_date": fromDate,
            "to_date": toDate,
            "order": orderProperty,
            "limit": limit("calls", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly)

    static let locationSharing = Tool(
        name: locationSharingName,
        title: "List live-location sharing",
        description: """
            Lists live-location sharing. The coordinates sit in a binary field that this server does not decode. \(liveReadNote)

            Returns \(Configuration.defaultLimit) rows to a page, as one list: first the sessions you started (chat, when, when they end), newest first, then who they were shared with, latest expiry first.
            """,
        inputSchema: object(properties: [
            "limit": limit("rows", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly)

    static let labels = Tool(
        name: labelsName,
        title: "List labels",
        description: """
            Lists the WhatsApp Business labels or, with 'label_id', what carries one label. Labels exist only on accounts that use them. \(liveReadNote)

            Returns \(Configuration.defaultLimit) rows to a page: the labels in WhatsApp's own order, each with its id, name, colour id and how many chats or contacts carry it, or what carries the label, newest first.
            """,
        inputSchema: object(properties: [
            "label_id": identifier(
                "Optional label id from this tool's own list. Omit to list the labels.",
                range: Configuration.labelIdentifierRange),
            "limit": limit("rows", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly)

    static let addressBook = Tool(
        name: addressBookName,
        title: "Search WhatsApp's address book",
        description: """
            Looks up people in WhatsApp's own copy of your address book, by name: full, given and last name, business name, phone number, LID, WhatsApp id, username and 'about' text. Matching ignores case and accents. It is WhatsApp's own table and can disagree with any other address book. \(liveReadNote)

            Returns \(Configuration.defaultLimit) entries to a page.
            """,
        inputSchema: object(properties: [
            "name": string(
                "Optional text to match against the names, phone number, LID, WhatsApp id, "
                    + "username and 'about' text."),
            "limit": limit("entries", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly)

    static let lidLookup = Tool(
        name: lidLookupName,
        title: "Look up a LID or phone number",
        description: """
            Looks up one …@lid address or one phone number in WhatsApp's LID and extended-chat databases. Finding nothing means that WhatsApp stored no pairing for that value on this Mac, not that none exists; the coverage of these tables has not been measured. \(liveReadNote)

            Returns \(Configuration.defaultLimit) records to a page, table by table: every pairing and name WhatsApp recorded for the value, each labelled with the table it came from.
            """,
        inputSchema: object(
            properties: [
                "value": string("A LID (with or without @lid) or a phone number (digits)."),
                "limit": limit("records", range: Configuration.limitRange, default: Configuration.defaultLimit),
                "offset": offset,
            ], required: ["value"]),
        annotations: readOnly)

    static let channels = Tool(
        name: channelsName,
        title: "List channels",
        description: """
            Lists the WhatsApp channels this Mac knows about, by name; matching on the name ignores case and accents. \(liveReadNote)

            Returns \(Configuration.defaultLimit) channels to a page, each with its address, its name and who added it.
            """,
        inputSchema: object(properties: [
            "name": string("Optional text to match against the channel name."),
            "limit": limit("channels", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly)

    // MARK: Raw database access

    private static let databaseProperty: Value = .object([
        "type": .string("string"),
        "enum": .array(AllowedDatabase.allCases.map { .string($0.rawValue) }),
        "description": .string(
            "Which of WhatsApp's databases to read. A fixed list: the container also holds "
                + "encryption keys that no tool here opens."),
    ])

    private static let liveDatabaseNote = """
        Reads the database live, through WhatsApp's write-ahead log, so the newest rows \
        are included; the answer says when it was read. Only the tables the database \
        itself declares can be read — not SQLite's internal ones, such as raw pages.
        """

    static let dbTables = Tool(
        name: dbTablesName,
        title: "List database tables",
        description: """
            Lists the tables and views of one of WhatsApp's local databases (chat store, contacts, call history, labels, locations, stickers, status, channels and the rest). \(liveDatabaseNote)

            Returns \(Configuration.defaultTableLimit) names to a page, by name, with no rows.
            """,
        inputSchema: object(
            properties: [
                "db": databaseProperty,
                "limit": limit(
                    "tables", range: Configuration.tableLimitRange,
                    default: Configuration.defaultTableLimit),
                "offset": offset,
            ], required: ["db"]),
        annotations: readOnly)

    static let dbSchema = Tool(
        name: dbSchemaName,
        title: "Read database schema",
        description: """
            Reads the CREATE statements of one database, or of one table and its indexes with 'table'. The schema is WhatsApp's own and undocumented. \(liveDatabaseNote)

            Returns \(Configuration.defaultSchemaLimit) statements to a page, tables first, then views, then indexes, each whole, with no rows.
            """,
        inputSchema: object(
            properties: [
                "db": databaseProperty,
                "table": string("Optional table or view name from whatsapp_list_db_tables. Omit for everything."),
                "limit": limit(
                    "statements", range: Configuration.schemaLimitRange,
                    default: Configuration.defaultSchemaLimit),
                "offset": offset,
            ], required: ["db"]),
        annotations: readOnly)

    static let dbQuery = Tool(
        name: dbQueryName,
        title: "Query a database",
        description: """
            Runs one SELECT (or WITH … SELECT) statement against one of WhatsApp's databases. A long-running statement is stopped. Column names are WhatsApp's and change between versions. \(liveDatabaseNote)

            Returns \(Configuration.defaultQueryLimit) rows to a page, fewer when they are wide, in the statement's own order, as tab-separated text, with a blob shown as its size and every value cut to at most \(Configuration.cellWidth) characters, fewer when the statement names many columns.

            Refuses anything else: a second statement, ATTACH, PRAGMA, and any statement that would change data.
            """,
        inputSchema: object(
            properties: [
                "db": databaseProperty,
                "sql": string("A single SELECT or WITH … SELECT statement."),
                "limit": limit(
                    "rows", range: Configuration.queryLimitRange,
                    default: Configuration.defaultQueryLimit),
                "offset": offset,
            ], required: ["db", "sql"]),
        annotations: readOnly)

}
