import Foundation
import Testing
@testable import StorageHubCore

struct RegistryTests {
    let home = URL(fileURLWithPath: "/tmp/fake-home")

    @Test func idsAreUniqueSnakeCase() {
        let targets = TargetRegistry.staticTargets(.init(home: home, env: [:]))
        let ids = targets.map(\.id)
        #expect(Set(ids).count == ids.count)
        for id in ids {
            #expect(id.range(of: "^[a-z0-9_]+$", options: .regularExpression) != nil, "bad id \(id)")
        }
    }

    @Test func manualTargetsNeverHaveCleanActions() {
        for target in TargetRegistry.staticTargets(.init(home: home, env: [:])) where target.risk == .manual {
            if case .none = target.cleanAction { continue }
            Issue.record("\(target.id) is manual but has a clean action")
        }
    }

    @Test func dockerVolumesAreReportOnly() throws {
        let volumes = try #require(TargetRegistry.staticTargets(.init(home: home, env: [:])).first { $0.id == "docker_volumes" })
        #expect(volumes.risk == .manual)
        if case .none = volumes.cleanAction {} else { Issue.record("volumes must not be cleanable") }
    }

    @Test func environmentOverridesAreHonoured() {
        let env = ["NPM_CONFIG_CACHE": "/custom/npm", "CARGO_HOME": "/custom/cargo"]
        let targets = TargetRegistry.staticTargets(.init(home: home, env: env))
        guard case .paths(let npm) = targets.first(where: { $0.id == "npm_cache" })!.detection,
              case .paths(let cargo) = targets.first(where: { $0.id == "cargo_registry_cache" })!.detection else {
            Issue.record("unexpected detection"); return
        }
        #expect(npm.first?.path == "/custom/npm/_cacache")
        #expect(cargo.first?.path == "/custom/cargo/registry/cache")
    }

    @Test func dockerSizeParsing() {
        #expect(DockerDF.parseSize("1.2GB") == 1_200_000_000)
        #expect(DockerDF.parseSize("800MB (66%)") == 800_000_000)
        #expect(DockerDF.parseSize("12.5kB") == 12_500)
        #expect(DockerDF.parseSize("0B") == 0)
        #expect(DockerDF.parseSize("garbage") == nil)
    }

    @Test func dockerSystemDFFixture() throws {
        let fixture = """
        {"Active":"3","Reclaimable":"2.1GB (51%)","Size":"4.2GB","TotalCount":"9","Type":"Images"}
        {"Active":"1","Reclaimable":"0B (0%)","Size":"12.3kB","TotalCount":"2","Type":"Containers"}
        {"Active":"2","Reclaimable":"500MB (100%)","Size":"500MB","TotalCount":"4","Type":"Local Volumes"}
        {"Active":"0","Reclaimable":"1.5GB","Size":"1.5GB","TotalCount":"30","Type":"Build Cache"}
        """
        #expect(DockerDF.reclaimable(.images, from: fixture)?.bytes == 2_100_000_000)
        #expect(DockerDF.reclaimable(.containers, from: fixture)?.bytes == 0)
        #expect(DockerDF.reclaimable(.buildCache, from: fixture)?.bytes == 1_500_000_000)
        #expect(DockerDF.reclaimable(.volumes, from: fixture)?.bytes == 500_000_000)
        #expect(DockerDF.reclaimable(.images, from: "not json") == nil)
    }

    @Test func simctlUnavailableParsing() throws {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-16-0":[
          {"udid":"AAAA-1111","isAvailable":false,"name":"iPhone 14"},
          {"udid":"../../evil","isAvailable":false,"name":"x"}]}}
        """
        let root = URL(fileURLWithPath: "/devices")
        let parsed = try #require(OutputParser.simctlUnavailableDevices(devicesRoot: root).parse(json))
        #expect(parsed.paths.map(\.path) == ["/devices/AAAA-1111"])
    }

    @Test func libraryCacheTargetsSkipExcludedAndRunning() throws {
        let sandbox = try TempDir()
        for name in ["com.example.app", "com.apple.Safari", "Homebrew", "com.running.app", "plain-tool"] {
            try sandbox.dir("Library/Caches/\(name)")
        }
        try sandbox.file("Library/Caches/loose-file.txt")
        let targets = TargetRegistry.libraryCacheTargets(
            context: .init(home: sandbox.url, env: [:]), fs: LocalFileSystem(),
            runningBundleIDs: ["com.running.app"])
        #expect(Set(targets.map(\.name)) == ["com.example.app", "plain-tool"])
    }
}
