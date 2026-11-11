import Foundation

public protocol SamplingSleeper: Sendable {
    func sleep(seconds: TimeInterval, tolerance: TimeInterval) async throws
}

public struct SystemSamplingSleeper: SamplingSleeper {
    public init() {}
    public func sleep(seconds: TimeInterval, tolerance: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(seconds), tolerance: .seconds(tolerance))
    }
}

/// One cancellable timer for all observers. A background collection preference is an observer too.
public actor SamplingLoop {
    public private(set) var isScheduled = false
    private let sleeper: SamplingSleeper
    private let sample: @Sendable () async -> Void
    private var task: Task<Void, Never>?
    private var revision: UInt64 = 0
    private var sampling = false

    public init(sleeper: SamplingSleeper = SystemSamplingSleeper(), sample: @escaping @Sendable () async -> Void) {
        self.sleeper = sleeper; self.sample = sample
    }

    public func configure(observers: Int, mode: SamplingMode, policy: SamplingPolicy = .init(), revision: UInt64) {
        guard revision > self.revision else { return }
        self.revision = revision
        task?.cancel()
        task = nil
        isScheduled = observers > 0 && mode != .paused
        guard isScheduled, let interval = policy.interval(for: mode) else { return }
        let sleeper = self.sleeper
        // Never retain the loop or UI owner across a sleep.
        task = Task { [weak self] in
            await self?.sampleIfCurrent(revision)
            while !Task.isCancelled {
                do { try await sleeper.sleep(seconds: interval, tolerance: policy.tolerance(for: mode)) }
                catch { return }
                guard !Task.isCancelled else { return }
                await self?.sampleIfCurrent(revision)
            }
        }
    }

    private func sampleIfCurrent(_ revision: UInt64) async {
        guard revision == self.revision, isScheduled, !sampling, !Task.isCancelled else { return }
        sampling = true
        defer { sampling = false }
        await sample()
    }

    deinit { task?.cancel() }
}
