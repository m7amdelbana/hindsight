// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Hindsight",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Hindsight", targets: ["Hindsight"]),
        .executable(name: "hindsight-check", targets: ["HindsightCheck"]),
    ],
    targets: [
        .target(
            name: "HindsightCore",
            path: "Sources/HindsightCore"
        ),
        .executableTarget(
            name: "Hindsight",
            dependencies: ["HindsightCore"],
            path: "Sources/Hindsight"
        ),
        .executableTarget(
            name: "HindsightCheck",
            dependencies: ["HindsightCore"],
            path: "Sources/HindsightCheck"
        ),
    ]
)
