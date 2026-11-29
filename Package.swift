// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AntigravityLimits",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AntigravityLimits", targets: ["AntigravityLimits"]),
    ],
    targets: [
        .target(
            name: "AntigravityCore",
            path: "Sources/AntigravityCore"
        ),
        .executableTarget(
            name: "AntigravityLimits",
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
