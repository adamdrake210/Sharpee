// swift-tools-version: 6.2
// EditorCore: the project model, operations, undo and the resolver.
// Plain Swift (Foundation only), so it can be unit-tested in seconds without rendering video.
// Run the tests with:  cd Packages/EditorCore && swift test
import PackageDescription

let package = Package(
    name: "EditorCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "EditorCore", targets: ["EditorCore"]),
    ],
    targets: [
        .target(name: "EditorCore"),
        .testTarget(name: "EditorCoreTests", dependencies: ["EditorCore"]),
    ]
)
