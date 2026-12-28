// swift-tools-version:6.0
import PackageDescription

// Vitalis: a local-first health log for macOS. The shared kit (LLM client, SQLite, sibling IPC) is in the folder next to this one.
// Language mode 5 so the Command Line Tools toolchain is enough.
let package = Package(
    name: "Vitalis",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "VitalisApp", targets: ["VitalisApp"]),
        .executable(name: "vitalisctl", targets: ["vitalisctl"]),
        // The safety rules only (code and rule files, no health data, no storage), so Jarvis can run the same gate in process.
        .library(name: "VitalisSafety", targets: ["VitalisSafety"]),
    ],
    dependencies: [
        .package(path: "../jarvis-kit"),
    ],
    targets: [
        // Pure Swift, no dependencies: the safety gate. Rules live in Sources/VitalisSafety/Resources as data.
        .target(name: "VitalisSafety", resources: [.copy("Resources")]),
        .target(name: "VitalisCore",
                dependencies: ["VitalisSafety",
                               .product(name: "KitCore", package: "jarvis-kit"), .product(name: "KitLLM", package: "jarvis-kit"),
                               .product(name: "KitStore", package: "jarvis-kit"), .product(name: "KitIPC", package: "jarvis-kit")]),
        .executableTarget(name: "VitalisApp", dependencies: ["VitalisCore", "VitalisSafety",
                                                              .product(name: "KitCore", package: "jarvis-kit"), .product(name: "KitIPC", package: "jarvis-kit")]),
        .executableTarget(name: "vitalisctl", dependencies: ["VitalisCore", "VitalisSafety",
                                                              .product(name: "KitCore", package: "jarvis-kit"), .product(name: "KitLLM", package: "jarvis-kit"),
                                                              .product(name: "KitIPC", package: "jarvis-kit")]),
        .testTarget(name: "SafetyTests", dependencies: ["VitalisSafety"]),
        .testTarget(name: "VitalisTests", dependencies: ["VitalisApp", "VitalisCore", "VitalisSafety",
                                                         .product(name: "KitCore", package: "jarvis-kit"), .product(name: "KitStore", package: "jarvis-kit"),
                                                         .product(name: "KitIPC", package: "jarvis-kit"), .product(name: "KitLLM", package: "jarvis-kit")]),
    ],
    swiftLanguageModes: [.v5]
)
