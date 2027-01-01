import Foundation

public enum ToolCatalog {

    static let prefix = "whatsapp"

    public static let statusName = "whatsapp_status"
    public static let chatsName = "whatsapp_list_chats"
    public static let chatGetName = "whatsapp_get_chat"
    public static let searchName = "whatsapp_search"
    public static let messageGetName = "whatsapp_get_message"
    public static let groupGetName = "whatsapp_get_group"
    public static let mediaName = "whatsapp_list_media"
    public static let mediaGetName = "whatsapp_get_media"
    public static let mediaExportName = "whatsapp_export_media"
    public static let callsName = "whatsapp_list_calls"
    public static let locationSharingName = "whatsapp_list_location_sharing"
    public static let labelsName = "whatsapp_list_labels"
    public static let addressBookName = "whatsapp_list_address_book"
    public static let lidLookupName = "whatsapp_get_lid_pairings"
    public static let channelsName = "whatsapp_list_channels"
    public static let dbTablesName = "whatsapp_list_db_tables"
    public static let dbSchemaName = "whatsapp_get_db_schema"
    public static let dbQueryName = "whatsapp_query_db"

    public static func all() -> [Tool] {
        [
            ChosenFolders.tool(prefix: prefix),
            status, chats, chatGet, search, messageGet, groupGet, media, mediaGet, mediaExport, calls, locationSharing, labels, addressBook, lidLookup, channels, dbTables, dbSchema, dbQuery,
        ]
    }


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

    private static func string(_ description: String) -> Value {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func boolean(_ description: String, default def: Bool? = nil) -> Value {
        var schema: [String: Value] = ["type": .string("boolean"), "description": .string(description)]
        if let def { schema["default"] = .bool(def) }
        return .object(schema)
    }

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

    private static func stringArray(_ description: String, allowed: [String]) -> Value {
        .object([
            "type": .string("array"),
            "items": .object(["type": .string("string"), "enum": .array(allowed.map { .string($0) })]),
            "description": .string(description),
        ])
    }

    private static func identifier(
        _ description: String, range: ClosedRange<Int> = Configuration.identifierRange
    ) -> Value {
        integer(description, minimum: range.lowerBound, maximum: range.upperBound)
    }

    private static func limit(_ things: String, range: ClosedRange<Int>, default def: Int) -> Value {
        integer(
            "Most \(things) to return.", minimum: range.lowerBound,
            maximum: range.upperBound, default: def)
    }

    private static let offset: Value = integer(
        "Number of rows to skip.", minimum: Configuration.offsetRange.lowerBound,
        maximum: Configuration.offsetRange.upperBound, default: 0)

    private static let characterOffset: Value = integer(
        "Number of characters to skip.", minimum: Configuration.offsetRange.lowerBound,
        maximum: Configuration.offsetRange.upperBound, default: 0)

    private static let maxCharacters: Value = integer(
        "Most characters to return.",
        minimum: Configuration.maxCharactersRange.lowerBound,
        maximum: Configuration.maxCharactersRange.upperBound,
        default: Configuration.defaultMaxCharacters)

    private static let orderProperty: Value = .object([
        "type": .string("string"),
        "enum": .array([.string("newest"), .string("oldest")]),
        "default": .string("newest"),
        "description": .string("Sort direction by date, ties by id."),
    ])

    private static let fromDate: Value = string("Earliest moment, inclusive.")
    private static let toDate: Value = string("Latest moment, inclusive at the precision written.")

    private static let readOnly = Tool.Annotations(
        readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)

    private static let writesCopies = Tool.Annotations(
        readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false)


    static let status = Tool(
        name: statusName,
        title: "WhatsApp reachability",
        description: "Checks whether WhatsApp's local database can be read and reports what it holds.",
        inputSchema: object(properties: [:]),
        annotations: readOnly, effect: .read, on: "WhatsApp database")

    static let chats = Tool(
        name: chatsName,
        title: "List chats",
        description: "Lists WhatsApp chats, optionally by name or kind, with archived and hidden ones on request.",
        inputSchema: object(properties: [
            "name": string("Text to match against the chat name."),
            "kinds": stringArray(
                "Kinds of chat to include; omitted, all kinds.",
                allowed: ChatKind.allCases.filter { $0 != .unknown }.map(\.rawValue)),
            "include_archived": boolean("Include archived chats.", default: false),
            "include_hidden": boolean("Include chats WhatsApp flags as hidden.", default: false),
            "limit": limit("chats", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "chat")

    static let chatGet = Tool(
        name: chatGetName,
        title: "Read one chat",
        description: "Reads the messages of one chat, optionally between two dates.",
        inputSchema: object(
            properties: [
                "chat_id": identifier("ID of a chat."),
                "from_date": fromDate,
                "to_date": toDate,
                "from_me": boolean("true for only your own messages, false for only theirs."),
                "starred_only": boolean("Only messages starred in WhatsApp.", default: false),
                "order": orderProperty,
                "limit": limit(
                    "messages", range: Configuration.messageLimitRange,
                    default: Configuration.defaultMessageLimit),
                "offset": offset,
            ],
            required: ["chat_id"]),
        annotations: readOnly, effect: .read, on: "chat")

    static let search = Tool(
        name: searchName,
        title: "Search messages",
        description: "Finds messages whose text contains a phrase, across every chat or within one.",
        inputSchema: object(
            properties: [
                "query": string("Text to find inside a message."),
                "chat_id": identifier("ID of a chat; omitted, every chat."),
                "from_date": fromDate,
                "to_date": toDate,
                "from_me": boolean("true for only your own messages, false for only theirs."),
                "starred_only": boolean("Only messages starred in WhatsApp.", default: false),
                "order": orderProperty,
                "limit": limit(
                    "messages", range: Configuration.messageLimitRange,
                    default: Configuration.defaultMessageLimit),
                "offset": offset,
            ],
            required: []),
        annotations: readOnly, effect: .read, on: "message")

    static let messageGet = Tool(
        name: messageGetName,
        title: "Read one message",
        description: "Reads everything the database holds about one message.",
        inputSchema: object(
            properties: [
                "message_id": identifier("ID of a message."),
                "character_offset": characterOffset,
                "max_characters": maxCharacters,
            ],
            required: ["message_id"]),
        annotations: readOnly, effect: .read, on: "message")

    static let media = Tool(
        name: mediaName,
        title: "List attachments",
        description: "Lists the photos, videos, voice notes, documents and other attachments shared in chats.",
        inputSchema: object(properties: [
            "chat_id": identifier("ID of a chat; omitted, every chat."),
            "kinds": stringArray("Kinds of attachment to include; omitted, all kinds.", allowed: MediaKind.allCases.map(\.rawValue)),
            "from_date": fromDate,
            "to_date": toDate,
            "from_me": boolean("true for only your own attachments, false for only theirs."),
            "order": orderProperty,
            "limit": limit(
                "attachments", range: Configuration.messageLimitRange,
                default: Configuration.defaultMessageLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "attachment")

    static let groupGet = Tool(
        name: groupGetName,
        title: "Read one group",
        description: "Reads the creation and naming details and the members of one group chat.",
        inputSchema: object(
            properties: [
                "chat_id": identifier("ID of a group chat."),
                "limit": limit("members", range: Configuration.limitRange, default: Configuration.defaultLimit),
                "offset": offset,
            ],
            required: ["chat_id"]),
        annotations: readOnly, effect: .read, on: "group")


    static let mediaGet = Tool(
        name: mediaGetName,
        title: "Describe an attachment file",
        description: "Reads the facts about the file behind one attachment.",
        inputSchema: object(
            properties: [
                "message_id": identifier("ID of the message that carries the attachment.")
            ], required: ["message_id"]),
        annotations: readOnly, effect: .read, on: "attachment")

    static let mediaExport = Tool(
        name: mediaExportName,
        title: "Export attachments to the chosen folder",
        description: "Copies the files behind attachments into the chosen folder.",
        inputSchema: object(
            properties: [
                "message_ids": .object([
                    "type": .string("array"),
                    "items": identifier("ID of a message."),
                    "minItems": .int(Configuration.exportRange.lowerBound),
                    "maxItems": .int(Configuration.exportRange.upperBound),
                    "description": .string("IDs of the messages that carry the attachments."),
                ])
            ], required: ["message_ids"]),
        annotations: writesCopies, effect: .create, on: "attachment copy")


    static let calls = Tool(
        name: callsName,
        title: "List calls",
        description: "Lists WhatsApp's voice and video calls, optionally between two dates.",
        inputSchema: object(properties: [
            "from_date": fromDate,
            "to_date": toDate,
            "order": orderProperty,
            "limit": limit("calls", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "call")

    static let locationSharing = Tool(
        name: locationSharingName,
        title: "List live-location sharing",
        description: "Lists live-location sharing sessions started by the person and shared with them.",
        inputSchema: object(properties: [
            "limit": limit("rows", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "location sharing")

    static let labels = Tool(
        name: labelsName,
        title: "List labels",
        description: "Lists WhatsApp Business labels, or what carries one label.",
        inputSchema: object(properties: [
            "label_id": identifier("ID of one label, to list what carries it.", range: Configuration.labelIdentifierRange),
            "limit": limit("rows", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "label")

    static let addressBook = Tool(
        name: addressBookName,
        title: "Search WhatsApp's address book",
        description: "Looks up people in WhatsApp's own copy of the address book.",
        inputSchema: object(properties: [
            "name": string("Text to match against names, phone number, LID, WhatsApp ID, username and 'about' text."),
            "limit": limit("entries", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "address book entry")

    static let lidLookup = Tool(
        name: lidLookupName,
        title: "Look up a LID or phone number",
        description: "Looks up the pairings WhatsApp stored for a LID address or a phone number.",
        inputSchema: object(
            properties: [
                "value": string("A LID, with or without @lid, or a phone number in digits."),
                "limit": limit("records", range: Configuration.limitRange, default: Configuration.defaultLimit),
                "offset": offset,
            ], required: ["value"]),
        annotations: readOnly, effect: .read, on: "LID pairing")

    static let channels = Tool(
        name: channelsName,
        title: "List channels",
        description: "Lists the WhatsApp channels this Mac knows about.",
        inputSchema: object(properties: [
            "name": string("Text to match against the channel name."),
            "limit": limit("channels", range: Configuration.limitRange, default: Configuration.defaultLimit),
            "offset": offset,
        ]),
        annotations: readOnly, effect: .read, on: "channel")


    private static let databaseProperty: Value = .object([
        "type": .string("string"),
        "enum": .array(AllowedDatabase.allCases.map { .string($0.rawValue) }),
        "description": .string("Which of WhatsApp's databases to read."),
    ])

    static let dbTables = Tool(
        name: dbTablesName,
        title: "List database tables",
        description: "Lists the tables and views of one of WhatsApp's local databases.",
        inputSchema: object(
            properties: [
                "db": databaseProperty,
                "limit": limit(
                    "tables", range: Configuration.tableLimitRange,
                    default: Configuration.defaultTableLimit),
                "offset": offset,
            ], required: ["db"]),
        annotations: readOnly, effect: .read, on: "database")

    static let dbSchema = Tool(
        name: dbSchemaName,
        title: "Read database schema",
        description: "Reads the CREATE statements of one WhatsApp database, or of one table.",
        inputSchema: object(
            properties: [
                "db": databaseProperty,
                "table": string("Name of one table or view; omitted, the whole database."),
                "limit": limit(
                    "statements", range: Configuration.schemaLimitRange,
                    default: Configuration.defaultSchemaLimit),
                "offset": offset,
            ], required: ["db"]),
        annotations: readOnly, effect: .read, on: "database")

    static let dbQuery = Tool(
        name: dbQueryName,
        title: "Query a database",
        description: "Runs one SELECT statement on one of WhatsApp's databases.",
        inputSchema: object(
            properties: [
                "db": databaseProperty,
                "sql": string("A single SELECT or WITH … SELECT statement."),
                "limit": limit(
                    "rows", range: Configuration.queryLimitRange,
                    default: Configuration.defaultQueryLimit),
                "offset": offset,
            ], required: ["db", "sql"]),
        annotations: readOnly, effect: .read, on: "database")

}
