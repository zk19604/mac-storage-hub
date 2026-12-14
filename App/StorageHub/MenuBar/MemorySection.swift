import StorageHubCore
import SwiftUI

/// Popover block: pressure, RAM used, top three apps with Quit, and the suggestion summary.
struct MemorySection: View {
    @Environment(AppModel.self) private var model
    let openApps: () -> Void
    @State private var forceQuitTarget: ProcessGroup?

    var body: some View {
        let memory = model.memory
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                MonoLabel("memory", size: 9)
                Spacer()
                PressureMark(pressure: memory.pressure)
            }
            if let stats = memory.memory {
                MemoryBar(memory: stats, showLegend: false)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(MemoryFormat.bytes(stats.usedBytes)).font(Theme.title(20))
                    MonoLabel("used of \(MemoryFormat.bytes(stats.totalBytes))", size: 9)
                }
                ForEach(memory.topApps) { group in
                    HStack(spacing: 8) {
                        Text(verbatim: DisplayText.escaped(group.displayName)).font(Theme.body(12)).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text(MemoryFormat.bytes(group.footprintBytes))
                            .font(Theme.mono(11))
                            .foregroundStyle(Theme.graphite)
                        QuitControl(memory: memory, group: group) { forceQuitTarget = $0 }
                            .frame(minWidth: 44, alignment: .trailing)
                    }
                }
                if !memory.suggestions.isEmpty {
                    Button(action: openApps) {
                        Text(summary(memory)).multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.sheetQuiet)
                }
            } else {
                Aside(text: "reading memory")
            }
        }
        .forceQuitConfirmation($forceQuitTarget, memory: memory)
    }

    private func summary(_ memory: MemoryModel) -> String {
        let count = memory.suggestions.count
        let noun = count == 1 ? "app" : "apps"
        return "\(count) \(noun) could be quit to free ~\(MemoryFormat.bytes(memory.suggestedBytes))"
    }
}
