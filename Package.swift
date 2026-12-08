// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentBell",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/lance2016/key-vault-kit.git", .upToNextMinor(from: "0.1.0")),
    ],
    targets: [
        // Pure logic: no AppKit or SwiftUI, fully unit-testable.
        .target(name: "BellCore"),
        // The menu bar app: status item, panel, notifications.
        .executableTarget(name: "AgentBell", dependencies: [
            "BellCore",
            .product(name: "KeyVaultStore", package: "key-vault-kit"),
        ]),
        // Run by Claude Code for each hook event; Foundation and BellCore only, so it starts fast.
        .executableTarget(name: "agent-bell-hook", dependencies: ["BellCore"]),
        .testTarget(name: "BellCoreTests", dependencies: ["BellCore"]),
        // Tests the real macOS navigation state with fixtures; never launches the app.
        .testTarget(name: "AgentBellTests", dependencies: ["AgentBell", "BellCore"]),
    ]
)
