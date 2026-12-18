// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Seatify",
    platforms: [
        .macOS(.v12),
        .iOS(.v15),
    ],
    products: [
        .library(name: "Seatify", targets: ["Seatify"]),
    ],
    targets: [
        .target(name: "Seatify"),
        .testTarget(
            name: "SeatifyTests",
            dependencies: ["Seatify"],
            exclude: ["Fixtures/record.sh", "Fixtures/record-distribution.sh", "Fixtures/record-processes.sh", "Fixtures/record-trials.sh"],
            resources: [.copy("Fixtures/Recorded")]
        ),
    ]
)
