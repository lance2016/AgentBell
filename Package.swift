// swift-tools-version: 6.0
import Foundation
import PackageDescription

/// Pages kept only on this machine: a Swift package at LocalExtensions/ (gitignored, usually a
/// symlink) whose AgentBellExtensions product lists them. Without it the app builds as published.
/// SwiftPM caches the evaluated manifest by its text, so after adding or removing the folder run
/// `swift package purge-cache && swift package reset`.
/// Only the entry itself is looked at: the manifest's sandbox cannot read where a symlink points.
/// scripts/release.sh sets AGENTBELL_PUBLIC_BUILD, so what it uploads never carries them.
let hasLocalExtensions = ProcessInfo.processInfo.environment["AGENTBELL_PUBLIC_BUILD"] == nil
    && (try? FileManager.default.attributesOfItem(
    atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("LocalExtensions").path
    )) != nil

let package = Package(
    name: "AgentBell",
    platforms: [.macOS(.v14)],
    dependencies: [
        // In this repository, so CI and anyone cloning can build; robot-api-console points here too.
        .package(path: "Packages/key-vault-kit"),
        // Local-network messaging any app can build on; the review features register their kinds on it.
        .package(path: "Packages/peer-message-kit"),
        // Colours, layout and small controls shared by every page, and by other apps' pages.
        .package(path: "Packages/bell-ui-kit"),
    ] + (hasLocalExtensions ? [.package(path: "LocalExtensions")] : []),
    targets: [
        // What everything else stands on: running processes, the login shell, paths, the
        // log, locating git and glab. Knows no session, task or review.
        .target(name: "BellSupport"),
        // Claude Code's hook events, the socket they arrive on and the settings that
        // install the hooks: all the hook program needs, so it starts fast.
        .target(name: "BellHooks", dependencies: ["BellSupport"]),
        // Pure logic: no AppKit or SwiftUI, fully unit-testable.
        .target(name: "BellCore", dependencies: [
            "BellSupport",
            "BellHooks",
            .product(name: "PeerWire", package: "peer-message-kit"),
            .product(name: "PeerTransport", package: "peer-message-kit"),
        ]),
        // Features: each hands the app its pages and cards (BellUI's FeaturePage) and knows
        // nothing of the app or of the other features.
        .target(name: "ToolboxFeature", dependencies: ["BellCore", .product(name: "BellUI", package: "bell-ui-kit")]),
        .target(name: "NetworkFeature", dependencies: ["BellCore", .product(name: "BellUI", package: "bell-ui-kit")]),
        .target(name: "QuickLinksFeature", dependencies: ["BellCore", .product(name: "BellUI", package: "bell-ui-kit")]),
        .target(name: "CommandsFeature", dependencies: ["BellCore", .product(name: "BellUI", package: "bell-ui-kit")]),
        .target(name: "SecretsFeature", dependencies: [
            .product(name: "BellUI", package: "bell-ui-kit"),
            .product(name: "KeyVaultCore", package: "key-vault-kit"),
            .product(name: "KeyVaultStore", package: "key-vault-kit"),
        ]),
        // The menu bar app: status item, panel, notifications.
        .executableTarget(name: "AgentBell", dependencies: [
            "BellSupport",
            "BellHooks",
            "BellCore",
            "QuickLinksFeature",
            "CommandsFeature",
            "ToolboxFeature",
            "NetworkFeature",
            "SecretsFeature",
            .product(name: "BellUI", package: "bell-ui-kit"),
            .product(name: "KeyVaultStore", package: "key-vault-kit"),
            .product(name: "PeerWire", package: "peer-message-kit"),
            .product(name: "PeerTransport", package: "peer-message-kit"),
            .product(name: "PeerRuntime", package: "peer-message-kit"),
            .product(name: "PeerChat", package: "peer-message-kit"),
        ] + (hasLocalExtensions ? [.product(name: "AgentBellExtensions", package: "LocalExtensions")] : []),
        // Not canImport: a module left in .build from an earlier build would pass it.
        swiftSettings: hasLocalExtensions ? [.define("LOCAL_EXTENSIONS")] : []),
        // Run by Claude Code for each hook event; links only the hook layer, so it starts fast.
        .executableTarget(name: "agent-bell-hook", dependencies: ["BellHooks"]),
        .testTarget(name: "BellCoreTests", dependencies: ["BellSupport", "BellHooks", "BellCore"]),
        // Tests the real macOS navigation state with fixtures; never launches the app.
        .testTarget(name: "AgentBellTests", dependencies: [
            "AgentBell", "BellCore", "QuickLinksFeature", "CommandsFeature",
            .product(name: "BellUI", package: "bell-ui-kit"),
        ]),
    ]
)
