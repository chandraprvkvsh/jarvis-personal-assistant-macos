// swift-tools-version:6.0
import PackageDescription

// Evening review, personal dates and decisions. Foundation only, no storage; builds on macOS and Linux.
let package = Package(
    name: "KitRituals",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KitRituals", targets: ["KitRituals"]),
    ],
    dependencies: [
        .package(path: "../KitAdvice"),
    ],
    targets: [
        .target(name: "KitRituals", dependencies: [.product(name: "KitAdvice", package: "KitAdvice")]),
        .testTarget(name: "KitRitualsTests", dependencies: ["KitRituals"]),
    ],
    swiftLanguageModes: [.v5]
)
