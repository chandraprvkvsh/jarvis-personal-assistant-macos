// swift-tools-version:6.0
import PackageDescription

// One turn of talk: the app model, voice states, spoken approvals and the crisis gate. Foundation only; builds on macOS and Linux.
let package = Package(
    name: "ConsoleCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ConsoleCore", targets: ["ConsoleCore"]),
    ],
    dependencies: [
        .package(path: "../KitAdvice"),
    ],
    targets: [
        .target(name: "ConsoleCore", dependencies: [.product(name: "KitAdvice", package: "KitAdvice")]),
        .testTarget(name: "ConsoleCoreTests", dependencies: ["ConsoleCore"]),
    ],
    swiftLanguageModes: [.v5]
)
