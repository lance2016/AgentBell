// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "bell-ui-kit",
    platforms: [.macOS(.v14)],
    products: [
        // Colours, type, layout constants and the small controls every page shares.
        .library(name: "BellUI", targets: ["BellUI"]),
    ],
    targets: [
        .target(name: "BellUI"),
    ]
)
