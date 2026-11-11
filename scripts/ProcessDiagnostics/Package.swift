// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "ProcessDiagnostics", platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../Packages/StorageHubCore")],
    targets: [.executableTarget(name: "ProcessDiagnostics", dependencies: [.product(name: "StorageHubCore", package: "StorageHubCore")])])
