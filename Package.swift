// swift-tools-version: 6.2
import PackageDescription

// WHY: Command Line Tools ship Testing without its macro plugin, so use swift-testing from source.
let testing: Target.Dependency = .product(name: "Testing", package: "swift-testing")

let package = Package(
    name: "Glossa",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Glossa", targets: ["Glossa"]),
        .executable(name: "GlossaBrowserHost", targets: ["GlossaBrowserHost"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-testing.git", branch: "release/6.2"),
        .package(url: "https://github.com/sparkle-project/Sparkle", .upToNextMinor(from: "2.10.0")),
    ],
    targets: [
        .target(name: "GlossaCore"),
        .target(name: "CSherpaOnnxABI"),
        .target(name: "GlossaEngines", dependencies: ["GlossaCore", "CSherpaOnnxABI"]),
        .target(name: "GlossaCapture", dependencies: ["GlossaCore"]),
        .target(name: "GlossaCanvas", dependencies: ["GlossaCore"]),
        .executableTarget(name: "GlossaBrowserHost", dependencies: ["GlossaCore"]),
        .executableTarget(name: "Glossa", dependencies: [
            "GlossaCore", "GlossaEngines", "GlossaCapture", "GlossaCanvas",
            .product(name: "Sparkle", package: "Sparkle"),
        ]),
        .testTarget(name: "GlossaCoreTests", dependencies: ["GlossaCore", testing]),
        .testTarget(name: "GlossaEnginesTests", dependencies: ["GlossaEngines", testing]),
        .testTarget(name: "GlossaCaptureTests", dependencies: ["GlossaCapture", testing]),
        .testTarget(name: "GlossaCanvasTests", dependencies: ["GlossaCanvas", testing]),
        .testTarget(name: "GlossaTests", dependencies: ["Glossa", testing]),
    ]
)
