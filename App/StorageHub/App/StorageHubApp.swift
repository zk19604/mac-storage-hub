import SwiftUI

@main
struct StorageHubApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.window)

        Window("StorageHub", id: "main") {
            MainWindowView()
                .environment(model)
        }
        .defaultSize(width: 900, height: 620)

        Window("Weekly report", id: "report") {
            ReportView()
                .environment(model)
        }
        .defaultSize(width: 820, height: 760)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
