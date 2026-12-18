import Foundation
import WhatsAppMCPCore

await WhatsAppMCPServer.run(
    configuration: Configuration.parse(Array(CommandLine.arguments.dropFirst())))
