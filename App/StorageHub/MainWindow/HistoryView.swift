import StorageHubCore
import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Total reclaimed").font(.callout).foregroundStyle(.secondary)
                Text(ByteFormat.string(model.totalReclaimed)).font(.largeTitle.bold())
                Text("Includes items moved to the Trash. Space is only freed once the Trash is emptied.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            Divider()
            if model.cleanHistory.isEmpty {
                ContentUnavailableView("No cleanups yet", systemImage: "clock",
                                       description: Text("Every cleanup is logged here, including failures."))
            } else {
                List(model.cleanHistory) { entry in
                    HStack(alignment: .top) {
                        Image(systemName: entry.success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(entry.success ? Color.green : Color.orange)
                            .accessibilityLabel(entry.success ? "Succeeded" : "Failed")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(DisplayText.escaped(entry.targetID)).font(.body.monospaced())
                            Text("\(entry.timestamp.formatted(date: .abbreviated, time: .shortened)) · \(entry.method.label)")
                                .font(.caption).foregroundStyle(.secondary)
                            if let error = entry.error {
                                Text(DisplayText.escaped(error)).font(.caption).foregroundStyle(.red).lineLimit(2)
                            }
                        }
                        Spacer()
                        Text(ByteFormat.string(entry.bytesReclaimed)).monospacedDigit()
                    }
                }
            }
        }
        .navigationTitle("History")
        .task { await model.reloadHistory() }
    }
}
