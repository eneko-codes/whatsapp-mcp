import Foundation

public enum WhatsAppMCPServer {

    public static let name = "whatsapp-mcp"
    public static let version = "1.0.0"

    public static let instructions = """
        Read access to WhatsApp on this Mac: its local databases and the files of its attachments. Nothing here edits, deletes or sends, and there is no route to a network. Ids are row ids of the local database: look them up again rather than reusing one from an earlier conversation.

        Chats, people, messages and attachments are shown with their id and a name a person knows them by. Listings come \(Configuration.defaultLimit) rows to a page (messages \(Configuration.defaultMessageLimit)); the first lines of a result say what it left out and the exact arguments for the rest. A message's text is clipped in a row and whole in whatsapp_get_message. whatsapp_export_media copies attachments into ~/Downloads, the only place this server writes; pass the paths on to the servers that read images, PDFs, audio and video. whatsapp_list_db_tables, whatsapp_get_db_schema and whatsapp_query_db reach only the databases the sandbox's entitlement names, the fixed list of their db argument.

        If whatsapp_status says ACCESS DENIED, macOS refused the folder: it must be granted by hand, and whatsapp_status gives the steps. The database's shape is WhatsApp's own and may change: a missing table or column means the reads are wrong, not that nothing exists.
        """

    public static func run(configuration: Configuration) async {
        let databases = ContainerDatabases(containerDirectory: configuration.containerDirectory)
        let tools = WhatsAppTools(
            store: SystemWhatsAppStore(path: configuration.databasePath),
            explorer: LiveDatabaseExplorer(databases: databases),
            reader: LiveDomainReader(databases: databases),
            mediaFiles: MediaFiles(containerDirectory: configuration.containerDirectory),
            exporter: MediaExporter(destination: Configuration.downloadsDirectory))
        Diagnostics.started(version: version)
        await serveStandardStreams(
            handler: handler(tools: tools, log: CallLog(server: name).append))
    }

    public static func handler(
        tools: WhatsAppTools, log: @escaping @Sendable (String) -> Void
    ) -> MCPHandler {
        MCPHandler(
            name: name, version: version, instructions: instructions,
            catalog: ToolCatalog.all(), tools: tools, log: log)
    }
}
