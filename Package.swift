// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Limits",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Limits", targets: ["Limits"]),
    ],
    targets: [
        .target(
            name: "AntigravityCore",
            path: "Sources/AntigravityCore"
        ),
        .executableTarget(
            name: "Limits",
            dependencies: ["AntigravityCore"],
            path: "Sources/AntigravityLimits"
        ),
        .testTarget(
            name: "AntigravityLimitsTests",
            dependencies: ["AntigravityCore"],
            path: "Tests/AntigravityLimitsTests"
        ),
    ]
)
