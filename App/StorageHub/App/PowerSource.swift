import Foundation
import StorageHubCore
import IOKit.ps

/// Power conditions for picking the sampling cadence. Cheap enough to read on every scheduling pass.
struct PowerSource: PowerStateProvider {
    var isOnBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }

    var isLowPowerMode: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
}
