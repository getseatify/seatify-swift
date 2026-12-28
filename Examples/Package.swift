// swift-tools-version: 6.0

import PackageDescription

// The examples are a package of their own, so an application that uses the SDK does not download
// Sparkle.
let package = Package(
    name: "Examples",
    platforms: [
        .macOS(.v14),
    ],
    dependencies: [
        .package(name: "Seatify", path: ".."),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.10.0"),
    ],
    targets: [
        .executableTarget(name: "SwiftUIApp", dependencies: ["Seatify"], path: "SwiftUIApp"),
        .executableTarget(name: "CommandLineTool", dependencies: ["Seatify"], path: "CommandLineTool"),
        .executableTarget(name: "ImportLicense", dependencies: ["Seatify"], path: "ImportLicense"),
        .executableTarget(name: "LicenseClientTool", dependencies: ["Seatify"], path: "LicenseClientTool"),
        .executableTarget(name: "ConcurrentRuns", dependencies: ["Seatify"], path: "ConcurrentRuns"),
        .executableTarget(name: "Updates", dependencies: ["Seatify"], path: "Updates"),
        .executableTarget(
            name: "SparkleApp",
            dependencies: ["Seatify", .product(name: "Sparkle", package: "Sparkle")],
            path: "SparkleApp"
        ),
    ]
)
