// swift-tools-version:6.0
import PackageDescription

// Rules for advice, consent, crisis and health checks. Foundation only; builds on macOS and Linux. No third-party packages.
let package = Package(
    name: "KitAdvice",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KitAdvice", targets: ["KitAdvice"]),
    ],
    targets: [
        .target(name: "KitAdvice", resources: [.copy("Resources/health_copy.json"), .copy("Resources/html_entities.json")]),
        .testTarget(name: "KitAdviceTests", dependencies: ["KitAdvice"]),
    ],
    swiftLanguageModes: [.v5]
)
