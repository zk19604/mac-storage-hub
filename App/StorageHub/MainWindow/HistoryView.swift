import StorageHubCore
import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SheetPage(parts: ["history", "clean log"]) {
            HStack(alignment: .top, spacing: 0) {
                GridCell(label: "total reclaimed", mark: true, padding: 20, fillHeight: true) {
                    DisplayFigure(value: ByteFormat.string(model.totalReclaimed), size: 52)
                    Aside(text: "includes items moved to the Trash · space is freed once the Trash is emptied")
                }
                GridCell(label: "entries", fillHeight: true) {
                    Text("\(model.cleanHistory.count)").font(Theme.title(24))
                    Button("Weekly report") { model.openWindow?("report") }.buttonStyle(.sheet(.secondary))
                }
                .frame(width: 220)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.cleanHistory.isEmpty {
                        SheetEmptyState(title: "No cleanups yet", detail: "every cleanup is logged here, including failures")
                    }
                    ForEach(model.cleanHistory) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(entry.success ? "○" : "●").font(.system(size: 10))
                                .foregroundStyle(entry.success ? Theme.ink : Theme.signal)
                                .accessibilityLabel(entry.success ? "Succeeded" : "Failed")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: DisplayText.escaped(entry.targetID)).font(Theme.mono(12))
                                MonoLabel("\(entry.timestamp.formatted(date: .abbreviated, time: .shortened)) · \(entry.method.label)", size: 9)
                                if let error = entry.error {
                                    Text(verbatim: DisplayText.escaped(error)).font(Theme.body(11)).foregroundStyle(Theme.signal).lineLimit(2)
                                }
                            }
                            Spacer()
                            Text(ByteFormat.string(entry.bytesReclaimed)).font(Theme.mono(12))
                        }
                        .padding(.vertical, 8)
                        .overlay(alignment: .bottom) { Rule(color: Theme.faint) }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
            // Newest first: open at the top, not wherever the lazy stack's height estimate lands.
            .defaultScrollAnchor(.top)
        }
        .task { await model.reloadHistory() }
    }
}
