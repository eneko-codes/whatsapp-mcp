import Foundation
import WhatsAppMCPCore

// Launcher only. Everything testable lives in WhatsAppMCPCore, which the test target
// imports; an executable target cannot be imported.
//
// The extension passes no arguments. The flags `Configuration.parse` reads exist for a
// manual run against a copy of WhatsApp's container.
await WhatsAppMCPServer.run(
    configuration: Configuration.parse(Array(CommandLine.arguments.dropFirst())))
