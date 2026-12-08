// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentBell",
    platforms: [.macOS(.v14)],
    dependencies: [
        // In this repository, so CI and anyone cloning can build; robot-api-console points here too.
        .package(path: "Packages/key-vault-kit"),
        // Local-network messaging any app can build on; the review features register their kinds on it.
        .package(path: "Packages/peer-message-kit"),
    ],
    targets: [
        // Pure logic: no AppKit or SwiftUI, fully unit-testable.
        .target(name: "BellCore", dependencies: [
            .product(name: "PeerWire", package: "peer-message-kit"),
            .product(name: "PeerTransport", package: "peer-message-kit"),
        ]),
        // The menu bar app: status item, panel, notifications.
        .executableTarget(name: "AgentBell", dependencies: [
            "BellCore",
            .product(name: "KeyVaultStore", package: "key-vault-kit"),
            .product(name: "PeerWire", package: "peer-message-kit"),
            .product(name: "PeerTransport", package: "peer-message-kit"),
            .product(name: "PeerRuntime", package: "peer-message-kit"),
            .product(name: "PeerChat", package: "peer-message-kit"),
        ]),
        // Run by Claude Code for each hook event; Foundation and BellCore only, so it starts fast.
        .executableTarget(name: "agent-bell-hook", dependencies: ["BellCore"]),
        .testTarget(name: "BellCoreTests", dependencies: ["BellCore"]),
        // Tests the real macOS navigation state with fixtures; never launches the app.
        .testTarget(name: "AgentBellTests", dependencies: ["AgentBell", "BellCore"]),
    ]
)
