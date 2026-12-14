import AppKit
import Foundation
import StorageHubCore

extension AppModel {
    private var bundleID: String { Bundle.main.bundleIdentifier ?? "com.storagehub.app" }

    /// Exactly what "Reset all data" removes, for the confirmation sheet.
    var resetTargets: [URL] {
        DataReset.targets(home: FileManager.default.homeDirectoryForCurrentUser, bundleID: bundleID)
    }

    /// Removes only StorageHub's own folders (through PathSafety) and its preferences, then quits so no
    /// in-memory state writes anything back. Returns outcomes if something failed (the app then stays open).
    func resetAllData() -> [DataReset.Outcome] {
        let outcomes = DataReset.run(home: FileManager.default.homeDirectoryForCurrentUser, bundleID: bundleID, fs: LocalFileSystem())
        let failed = outcomes.filter { $0.error != nil }
        Log.storage.notice("Reset all data: \(outcomes.count) folders, \(failed.count) failures")
        guard failed.isEmpty else { return outcomes }
        UserDefaults.standard.removePersistentDomain(forName: bundleID)
        UserDefaults.standard.synchronize()
        NSApp.terminate(nil)
        return outcomes
    }

    func copyDiagnostics() {
        let info = Bundle.main.infoDictionary ?? [:]
        var arch = "unknown"
        #if arch(arm64)
        arch = "arm64"
        #elseif arch(x86_64)
        arch = "x86_64"
        #endif
        let s = settings
        let flags: [String: String] = [
            "dryRun": "\(s.dryRun)", "safeTierPermanent": "\(s.safeTierPermanent)", "reviewTierPermanent": "\(s.reviewTierPermanent)",
            "monitorInBackground": "\(s.monitorInBackground)", "backgroundInterval": "\(s.backgroundIntervalSeconds)",
            "batterySaver": s.batterySaver.rawValue, "savingNow": "\(isSavingPower)", "quitSuggestions": "\(s.quitSuggestionsEnabled)",
            "greeting": "\(s.greeting.enabled)/\(s.greetingStyle.rawValue)", "report": "\(s.report.enabled)",
            "securityChecks": "\(s.securityChecksEnabled)", "temperatures": "\(s.showTemperatures)",
            "updateChecks": "\(s.updateChecksEnabled)", "appearance": s.appearance.rawValue,
            "projectFolders": "\(s.projectRoots.count)", "retentionDays": "\(s.historyRetentionDays)",
            "sensorsDisabled": "\(health.sensorsDisabledReason != nil)",
        ]
        let baseline: String = switch health.baseline {
        case .active(_, let n): "active (\(n) items)"
        case .needsReview(let corrupt): corrupt ? "corrupt, needs review" : "needs review"
        }
        let permissions: [String: String] = [
            "fullDiskAccess": "\(fdaStatus)", "securityBaseline": baseline, "thermal": health.thermal.word,
        ]
        var errors = RecentErrors.items
        if let diskError { errors.append(diskError) }
        if let securityError = health.securityError { errors.append(securityError) }
        errors += cleanHistory.compactMap(\.error).prefix(5)
        let input = DiagnosticsInput(
            appVersion: info["CFBundleShortVersionString"] as? String ?? "?", build: info["CFBundleVersion"] as? String ?? "?",
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString, architecture: arch,
            flags: flags, permissions: permissions, recentErrors: errors)
        let context = RedactionContext(home: FileManager.default.homeDirectoryForCurrentUser.path, userName: NSUserName(),
                                       fullName: NSFullUserName())
        let text = DiagnosticsReport.render(input, context: context)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
