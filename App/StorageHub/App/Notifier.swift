import Foundation
import UserNotifications

/// Lazy notification permission. Ad-hoc signed builds sometimes can't get authorization or have
/// notifications silently dropped; `post` reports failure so callers fall back to the panel.
/// Notification text never includes file paths.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    enum Destination: String { case greeting, report }

    var onOpen: ((Destination) -> Void)?
    private var center: UNUserNotificationCenter? {
        // UNUserNotificationCenter traps without a bundle identifier (for example when run unbundled).
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }
    private var delegateSet = false

    func post(id: String, title: String, body: String, destination: Destination) async -> Bool {
        guard let center else { return false }
        if !delegateSet { center.delegate = self; delegateSet = true }
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            break
        case .notDetermined:
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        default:
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = String(title.prefix(120))
        content.body = String(body.prefix(400))
        content.userInfo = ["destination": destination.rawValue]
        do {
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            return true
        } catch {
            return false
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let raw = response.notification.request.content.userInfo["destination"] as? String
        // Only our own two destinations are honoured; anything else in userInfo is ignored.
        guard let raw, let destination = Destination(rawValue: raw) else { return }
        await MainActor.run { onOpen?(destination) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner] }
}
