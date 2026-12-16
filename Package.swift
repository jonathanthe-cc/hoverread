// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "HoverRead",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HoverRead", targets: ["HoverRead"]),
    ],
    targets: [
        // Pure, testable logic: text filtering, table breaks, chunking, WAV decoding.
        .target(name: "HoverReadCore", path: "Sources/HoverReadCore"),
        // The menu bar app.
        .executableTarget(name: "HoverRead", dependencies: ["HoverReadCore"], path: "Sources/HoverRead"),
        // Fixture checks for HoverReadCore: `swift run HoverReadChecks`.
        // (A plain executable, because XCTest/Testing need the full Xcode toolchain.)
        .executableTarget(name: "HoverReadChecks", dependencies: ["HoverReadCore"], path: "Sources/HoverReadChecks"),
    ]
)
