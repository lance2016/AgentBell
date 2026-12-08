// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "key-vault-kit",
    platforms: [.macOS(.v14)],
    products: [
        // Pure logic: models, provider detection, import parsing, export formats.
        .library(name: "KeyVaultCore", targets: ["KeyVaultCore"]),
        // Keychain storage, Touch ID and the lock rules every app's UI goes through.
        .library(name: "KeyVaultStore", targets: ["KeyVaultStore"]),
    ],
    targets: [
        .target(name: "KeyVaultCore"),
        .target(name: "KeyVaultStore", dependencies: ["KeyVaultCore"]),
        .testTarget(name: "KeyVaultCoreTests", dependencies: ["KeyVaultCore"]),
        .testTarget(name: "KeyVaultStoreTests", dependencies: ["KeyVaultStore"]),
    ]
)
