// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "xclane",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "xclane", targets: ["xclane"]),
        .library(name: "XCLaneCore", targets: ["XCLaneCore"]),
        .library(name: "XCLaneMCP", targets: ["XCLaneMCP"]),
    ],
    targets: [
        .target(
            name: "XCLaneCore",
            dependencies: []
        ),
        .target(
            name: "XCLaneMCP",
            dependencies: ["XCLaneCore"]
        ),
        .executableTarget(
            name: "xclane",
            dependencies: ["XCLaneCore", "XCLaneMCP"]
        ),
        .testTarget(
            name: "XCLaneCoreTests",
            dependencies: ["XCLaneCore", "XCLaneMCP"]
        ),
    ]
)
