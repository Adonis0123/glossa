// swift-tools-version: 6.2
import PackageDescription

// Xcode is not required: everything builds with the Command Line Tools.
// The CLT ship Testing.framework without its macro plugin, so tests use swift-testing from source.
let testing: Target.Dependency = .product(name: "Testing", package: "swift-testing")

let package = Package(
    name: "Glossa",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Glossa", targets: ["Glossa"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-testing.git", branch: "release/6.2"),
        .package(url: "https://github.com/sparkle-project/Sparkle", .upToNextMinor(from: "2.10.0")),
    ],
    targets: [
        // Domain types, protocols and pure logic. No AppKit, no I/O.
        .target(name: "GlossaCore"),
        // Translation Engines: Apple, OpenAI-compatible, ChatGPT, Claude Code, Google Cloud.
        .target(name: "GlossaEngines", dependencies: ["GlossaCore"]),
        // Reading Source Text from the screen and listening for the Trigger Key.
        .target(name: "GlossaCapture", dependencies: ["GlossaCore"]),
        // The menu-bar app: composition root, Result Popover, image window, settings.
        .executableTarget(name: "Glossa", dependencies: [
            "GlossaCore", "GlossaEngines", "GlossaCapture",
            .product(name: "Sparkle", package: "Sparkle"),
        ]),
        .testTarget(name: "GlossaCoreTests", dependencies: ["GlossaCore", testing]),
        .testTarget(name: "GlossaEnginesTests", dependencies: ["GlossaEngines", testing]),
        .testTarget(name: "GlossaCaptureTests", dependencies: ["GlossaCapture", testing]),
        .testTarget(name: "GlossaTests", dependencies: ["Glossa", testing]),
    ]
)
