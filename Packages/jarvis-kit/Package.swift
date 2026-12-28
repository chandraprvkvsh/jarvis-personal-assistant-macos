// swift-tools-version:6.0
import PackageDescription

// Shared building blocks for the Jarvis suite of macOS apps (Jarvis, Vitalis).
// No third-party packages. Language mode 5 so the Command Line Tools toolchain is enough.
let package = Package(
    name: "JarvisKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KitCore", targets: ["KitCore"]),
        .library(name: "KitLLM", targets: ["KitLLM"]),
        .library(name: "KitStore", targets: ["KitStore"]),
        .library(name: "KitIPC", targets: ["KitIPC"]),
    ],
    targets: [
        .target(name: "KitCore"),
        .target(name: "KitLLM", dependencies: ["KitCore"]),
        .target(name: "KitStore", dependencies: ["KitCore"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "KitIPC", dependencies: ["KitCore"]),
        .testTarget(name: "KitTests", dependencies: ["KitCore", "KitLLM", "KitStore", "KitIPC"]),
    ],
    swiftLanguageModes: [.v5]
)
