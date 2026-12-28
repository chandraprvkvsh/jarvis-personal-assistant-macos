// swift-tools-version:6.0
import PackageDescription

// Reads calendar files (.ics) and Markdown notes. Foundation only; builds on macOS and Linux. It opens no files: callers pass strings and a clock.
let package = Package(
    name: "KitSources",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KitSources", targets: ["KitSources"]),
    ],
    targets: [
        .target(name: "KitSources"),
        .testTarget(name: "KitSourcesTests", dependencies: ["KitSources"]),
    ],
    swiftLanguageModes: [.v5]
)

