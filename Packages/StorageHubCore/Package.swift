// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "StorageHubCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "StorageHubCore", targets: ["StorageHubCore"]),
    ],
    targets: [
        .target(
            name: "StorageHubCore",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "StorageHubCoreTests",
            dependencies: ["StorageHubCore"],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
    ]
)
