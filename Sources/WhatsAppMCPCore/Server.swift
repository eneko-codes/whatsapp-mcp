import Foundation

public enum WhatsAppMCPServer {

    public static let name = "whatsapp-mcp"
    public static let version = "3.0.0"

    public static func run(configuration: Configuration) async {
        let databases = ContainerDatabases(containerDirectory: configuration.containerDirectory)
        let tools = WhatsAppTools(
            store: SystemWhatsAppStore(path: configuration.databasePath),
            explorer: LiveDatabaseExplorer(databases: databases),
            reader: LiveDomainReader(databases: databases),
            mediaFiles: MediaFiles(containerDirectory: configuration.containerDirectory),
            exporter: MediaExporter())
        Diagnostics.started(version: version)
        await serveStandardStreams(
            handler: handler(tools: tools, log: CallLog(server: name).append))
    }

    public static func handler(
        tools: WhatsAppTools, log: @escaping @Sendable (String) -> Void
    ) -> MCPHandler {
        MCPHandler(
            name: name, version: version,
            catalog: ToolCatalog.all(), tools: FolderChoosing(tools, server: name), log: log)
    }
}
