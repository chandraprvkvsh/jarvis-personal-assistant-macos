// swift-tools-version:6.0
import PackageDescription

// Wake word matching, echo guard and the voice session as a pure state machine (events in, effects out).
// No audio and no clock of its own; builds on macOS and Linux.
let package = Package(
    name: "KitVoice",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KitVoice", targets: ["KitVoice"]),
    ],
    targets: [
        .target(name: "KitVoice"),
        .testTarget(name: "KitVoiceTests", dependencies: ["KitVoice"]),
    ]
)
