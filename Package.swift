// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "whatsapp-mcp",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "WhatsAppMCPCore"),
        .executableTarget(
            name: "whatsapp-mcp",
            dependencies: ["WhatsAppMCPCore"],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Resources/Info.plist",
                ])
            ]
        ),
        .testTarget(name: "WhatsAppMCPCoreTests", dependencies: ["WhatsAppMCPCore"]),
    ]
)
