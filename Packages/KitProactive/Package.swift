// swift-tools-version:6.0
import PackageDescription

// The daily digest, quiet hours and the limit on interruptions. Foundation only, no storage; builds on macOS and Linux.
let package = Package(
    name: "KitProactive",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KitProactive", targets: ["KitProactive"]),
    ],
    dependencies: [
        .package(path: "../KitAdvice"),
    ],
    targets: [
        .target(name: "KitProactive", dependencies: [.product(name: "KitAdvice", package: "KitAdvice")]),
        .testTarget(name: "KitProactiveTests", dependencies: ["KitProactive"]),
    ],
    swiftLanguageModes: [.v5]
)
