// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacCleaner",
    platforms: [.macOS(.v26)],
    targets: [
        // Shared types + the ONLY code that can remove anything.
        .target(name: "CleanerCore"),
        // Read-only: whole-disk scanner and volume accounting.
        .target(name: "ScanKit", dependencies: ["CleanerCore"]),
        // Read-only: known locations -> CleanupItem.
        .target(name: "RulesKit", dependencies: ["CleanerCore"]),
        // Read-only: apps, orphans, large/old files, duplicates.
        .target(name: "InventoryKit", dependencies: ["CleanerCore"]),
        .target(name: "UICore", dependencies: ["CleanerCore"]),
        .target(name: "UIMain", dependencies: ["CleanerCore", "UICore"]),
        .target(name: "UILists", dependencies: ["CleanerCore", "UICore"]),
        .executableTarget(name: "MacCleaner", dependencies: [
            "CleanerCore", "ScanKit", "RulesKit", "InventoryKit", "UICore", "UIMain", "UILists",
        ]),
        // Read-only command line probe used for checking results. Cannot delete.
        .executableTarget(name: "mcprobe", dependencies: ["CleanerCore", "ScanKit"]),
        // Read-only MCP server, so Claude can ask about storage. Has no way to remove anything.
        .target(name: "MCPKit", dependencies: ["CleanerCore", "ScanKit", "RulesKit", "InventoryKit"]),
        .executableTarget(name: "mac-cleaner-mcp", dependencies: ["MCPKit"]),
        // Render screens with made-up data to PNG, for checking looks without opening the app.
        .executableTarget(name: "snapmain", dependencies: ["CleanerCore", "UICore", "UIMain"]),
        .executableTarget(name: "snaplists", dependencies: ["CleanerCore", "UICore", "UILists"]),
        .testTarget(name: "CleanerCoreTests", dependencies: ["CleanerCore"]),
        .testTarget(name: "ScanKitTests", dependencies: ["CleanerCore", "ScanKit"]),
        .testTarget(name: "RulesKitTests", dependencies: ["CleanerCore", "RulesKit"]),
        .testTarget(name: "MCPKitTests", dependencies: ["CleanerCore", "MCPKit"]),
        .testTarget(name: "AppModelTests", dependencies: ["CleanerCore", "UICore", "UIMain"]),
        .testTarget(name: "InventoryKitTests", dependencies: ["CleanerCore", "InventoryKit"]),
    ]
)
