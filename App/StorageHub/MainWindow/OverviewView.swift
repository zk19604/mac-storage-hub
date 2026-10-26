import Charts
import StorageHubCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    private struct CategoryTotal: Identifiable {
        let category: TargetCategory
        let bytes: Int64
        var id: TargetCategory { category }
    }

    private var totals: [CategoryTotal] {
        var sums: [TargetCategory: Int64] = [:]
        for target in model.targets where model.isSelectable(target) {
            sums[target.category, default: 0] += model.scan(for: target)?.bytes ?? 0
        }
        sums[.projectArtifacts] = model.artifacts.reduce(0) { $0 + $1.bytes }
        return sums.filter { $0.value > 0 }.map { CategoryTotal(category: $0.key, bytes: $0.value) }
            .sorted { $0.bytes > $1.bytes }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if model.isScanning {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: model.scanFraction)
                        Text(model.scanLabel).font(.callout).foregroundStyle(.secondary)
                    }
                }
                if model.lastScanDate == nil && !model.isScanning {
                    ContentUnavailableView(
                        "No scan yet", systemImage: "internaldrive",
                        description: Text("Scan to see what can be reclaimed. Nothing is deleted until you review and confirm."))
                } else if totals.isEmpty && !model.isScanning {
                    ContentUnavailableView(
                        "Nothing to reclaim", systemImage: "checkmark.circle",
                        description: Text("No caches or stale project folders worth cleaning were found."))
                } else {
                    chart
                }
            }
            .padding(24)
        }
        .navigationTitle("Overview")
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                if let space = model.diskSpace {
                    Text("\(ByteFormat.string(space.availableBytes)) free")
                        .font(.largeTitle.bold())
                    StorageBar(usedFraction: space.usedFraction).frame(width: 280)
                }
                if model.lastScanDate != nil {
                    Text("Reclaimable: \(ByteFormat.string(model.totalReclaimableBytes))")
                        .foregroundStyle(.secondary)
                }
                if let date = model.lastScanDate {
                    Text("Last scanned \(date.formatted(.relative(presentation: .named)))")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.isScanning {
                Button("Cancel") { model.cancelScan() }
            } else {
                Button(model.lastScanDate == nil ? "Scan" : "Rescan") { model.startScan() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var chart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reclaimable by category").font(.headline)
            Chart(totals) { item in
                BarMark(x: .value("Size", item.bytes), y: .value("TargetCategory", item.category.displayName))
                    .annotation(position: .trailing) {
                        Text(ByteFormat.string(item.bytes)).font(.caption).foregroundStyle(.secondary)
                    }
            }
            .chartXAxis(.hidden)
            .frame(height: CGFloat(max(totals.count, 1)) * 44 + 20)
            .accessibilityLabel("Reclaimable space by category")
        }
    }
}
