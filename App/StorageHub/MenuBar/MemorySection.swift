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
                Text("MEMORY").font(.caption2).tracking(1).foregroundStyle(.secondary)
                Spacer()
                PressureMark(pressure: memory.pressure)
            }
            if let stats = memory.memory {
                MemoryBar(memory: stats, showLegend: false)
                Text("\(MemoryFormat.bytes(stats.usedBytes)) used of \(MemoryFormat.bytes(stats.totalBytes))")
                    .font(.callout.monospacedDigit())
                ForEach(memory.topApps) { group in
                    HStack(spacing: 8) {
                        Text(verbatim: DisplayText.escaped(group.displayName)).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text(MemoryFormat.bytes(group.footprintBytes))
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                        QuitControl(memory: memory, group: group) { forceQuitTarget = $0 }
                            .frame(minWidth: 44, alignment: .trailing)
                    }
                }
                if !memory.suggestions.isEmpty {
                    Button(action: openApps) {
                        Text(summary(memory)).multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.link)
                    .font(.callout)
                }
            } else {
                Text("Reading memory…").foregroundStyle(.secondary)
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
