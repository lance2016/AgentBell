// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "peer-message-kit",
    platforms: [.macOS(.v14)],
    products: [
        // Pure protocol: frames, envelopes, kinds, replies, attachments and the exchange
        // that carries them. No networking, so it is tested over an in-memory pipe.
        .library(name: "PeerWire", targets: ["PeerWire"]),
        // Bonjour discovery and TCP connections that carry frames.
        .library(name: "PeerTransport", targets: ["PeerTransport"]),
        // The messenger an app holds: identity, kinds it takes, sending with retries,
        // capabilities, attachments kept by digest, and limits on what comes in.
        .library(name: "PeerRuntime", targets: ["PeerRuntime"]),
        // Chat on top of the messenger: text, images and stickers, one conversation per
        // colleague, kept on disk. Optional: an app that only needs its own kinds skips it.
        .library(name: "PeerChat", targets: ["PeerChat"]),
    ],
    targets: [
        .target(name: "PeerWire"),
        .target(name: "PeerTransport", dependencies: ["PeerWire"]),
        // The Rust messaging core in ../peer-core, built by its scripts/build-xcframework.sh:
        // discovery, sealed exchanges, trust and the outbox. `Messenger` drives it.
        .binaryTarget(name: "PeerCore", path: "PeerCore.xcframework"),
        .target(name: "PeerRuntime", dependencies: ["PeerWire", "PeerTransport", "PeerCore"]),
        .target(name: "PeerChat", dependencies: ["PeerRuntime"]),
        .testTarget(name: "PeerWireTests", dependencies: ["PeerWire"]),
        .testTarget(name: "PeerTransportTests", dependencies: ["PeerTransport"]),
        .testTarget(name: "PeerRuntimeTests", dependencies: ["PeerRuntime"]),
        .testTarget(name: "PeerChatTests", dependencies: ["PeerChat"]),
    ]
)
