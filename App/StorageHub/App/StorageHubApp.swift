import SwiftUI

@main
struct StorageHubApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView()
                .environment(model)
        } label: {
            Label(model.menuBarTitle, systemImage: "internaldrive")
        }
        .menuBarExtraStyle(.window)

        Window("StorageHub", id: "main") {
            MainWindowView()
                .environment(model)
        }
        .defaultSize(width: 900, height: 620)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
