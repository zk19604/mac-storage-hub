import Foundation
@testable import StorageHubCore

/// Hands out queued samples in order; repeats the last one when the queue runs dry.
final class FakeSampler: ProcessSampler, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [ProcessSample]
    init(_ samples: [ProcessSample]) { queue = samples }
    func push(_ sample: ProcessSample) { lock.withLock { queue.append(sample) } }
    func sample() -> ProcessSample {
        lock.withLock { queue.count > 1 ? queue.removeFirst() : queue[0] }
    }
}

struct FakeMemory: SystemMemoryReader {
    var snapshot: SystemMemorySnapshot? = SystemMemorySnapshot(
        totalBytes: 16_000, appBytes: 6_000, wiredBytes: 2_000, compressedBytes: 1_000, cachedFilesBytes: 4_000,
        freeBytes: 3_000)
    func read() -> SystemMemorySnapshot? { snapshot }
}

/// Memory reader that returns a scripted "used" figure per call.
final class ScriptedMemory: SystemMemoryReader, @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [UInt64]
    init(appBytes: [UInt64]) { apps = appBytes }
    func read() -> SystemMemorySnapshot? {
        let app = lock.withLock { apps.count > 1 ? apps.removeFirst() : apps[0] }
        return SystemMemorySnapshot(totalBytes: 100_000, appBytes: app, wiredBytes: 0, compressedBytes: 0,
                                    cachedFilesBytes: 0, freeBytes: 100_000 - app)
    }
}

final class FakeActivity: AppActivityProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [AppActivity]
    let trackingSince: Date
    init(_ apps: [AppActivity] = [], trackingSince: Date = .distantPast) {
        self.apps = apps
        self.trackingSince = trackingSince
    }
    func set(_ new: [AppActivity]) { lock.withLock { apps = new } }
    func runningApps() -> [AppActivity] { lock.withLock { apps } }
}

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
let gb: UInt64 = 1 << 30
let mb: UInt64 = 1 << 20

func proc(_ pid: Int32, start: UInt64 = 1, path: String?, name: String? = nil, footprint: UInt64 = 0,
          cpuNanos: UInt64 = 0, started: Date = t0) -> RawProcess {
    RawProcess(key: ProcessKey(pid: pid, startTime: start), path: path,
               name: name ?? path.map { ($0 as NSString).lastPathComponent } ?? "pid\(pid)",
               footprintBytes: footprint, cpuTimeNanos: cpuNanos, startDate: started)
}

func entry(_ pid: Int32, path: String?, name: String? = nil, footprint: UInt64 = 0, cpu: Double = 0) -> ProcessEntry {
    ProcessEntry(key: ProcessKey(pid: pid, startTime: 1), name: name ?? path.map { ($0 as NSString).lastPathComponent } ?? "pid\(pid)",
                 path: path, footprintBytes: footprint, cpuPercent: cpu, startDate: t0)
}

func sample(at seconds: TimeInterval, _ processes: [RawProcess]) -> ProcessSample {
    ProcessSample(date: t0.addingTimeInterval(seconds), monotonicNanos: UInt64(seconds * 1e9), processes: processes)
}

struct FakeProcessTime: ProcessTimeSource {
    var date: Date { t0 }
    var monotonicNanos: UInt64 { 0 }
}
