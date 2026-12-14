// swift-tools-version:5.10
import PackageDescription

// Private-API sensor reads, isolated in their own short-lived process. Core never imports this.
// The app runs it with a timeout and validates its stdout (SensorOutputParser).
let package = Package(
    name: "StorageHubSensors",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "storagehub-sensors", targets: ["storagehub-sensors"])],
    targets: [
        .executableTarget(name: "storagehub-sensors", linkerSettings: [.linkedFramework("IOKit")]),
    ]
)
