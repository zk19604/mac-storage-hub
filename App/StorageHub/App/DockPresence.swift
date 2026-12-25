import AppKit

/// Shows StorageHub in the Dock and Cmd-Tab while one of its windows is open, and only then. The app starts as a
/// menu bar agent (`LSUIElement`), so without this an open window can't be found again once it's covered.
@MainActor
final class DockPresence {
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(closing: nil) }
        })
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            // The closing window still counts as visible here, so leave it out.
            let closing = (note.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.update(closing: closing) }
        })
    }

    private func update(closing: ObjectIdentifier?) {
        let open = NSApp.windows.contains { window in
            ObjectIdentifier(window) != closing && Self.isAppWindow(window) && (window.isVisible || window.isMiniaturized)
        }
        let policy: NSApplication.ActivationPolicy = open ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Switching to .regular doesn't give the app the menu bar until it is activated again.
        if open { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Main, report and settings windows; not the popover, greeting panel or status item.
    private static func isAppWindow(_ window: NSWindow) -> Bool {
        !(window is NSPanel) && window.styleMask.contains(.titled)
    }
}
