import Foundation
import Observation
import StorageHubCore

/// Shared app state. Polls free space at most once a minute; no faster timers anywhere.
@MainActor
@Observable
final class AppModel {
    private(set) var diskSpace: DiskSpace?
    private(set) var diskError: String?

    @ObservationIgnored private let service: DiskSpaceService
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init(service: DiskSpaceService = VolumeDiskSpaceService()) {
        self.service = service
        refresh()
        startPolling()
    }

    var menuBarTitle: String {
        guard let diskSpace else { return "--" }
        return ByteFormat.string(diskSpace.availableBytes)
    }

    func refresh() {
        do {
            diskSpace = try service.current()
            diskError = nil
        } catch {
            diskError = error.localizedDescription
        }
    }

    private func startPolling() {
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.refresh()
            }
        }
    }
}
