// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SelectionProbe",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "SelectionProbe", path: "Sources/SelectionProbe")
    ]
)
