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
    ],
    targets: [
        .target(name: "PeerWire"),
        .target(name: "PeerTransport", dependencies: ["PeerWire"]),
        .target(name: "PeerRuntime", dependencies: ["PeerWire", "PeerTransport"]),
        .testTarget(name: "PeerWireTests", dependencies: ["PeerWire"]),
        .testTarget(name: "PeerTransportTests", dependencies: ["PeerTransport"]),
        .testTarget(name: "PeerRuntimeTests", dependencies: ["PeerRuntime"]),
    ]
)
