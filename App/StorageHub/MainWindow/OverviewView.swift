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
        SheetPage(parts: ["overview", "disk"]) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        GridCell(label: "free space", caption: model.diskSpace.map { "of \(ByteFormat.string($0.totalBytes))" }, mark: true, padding: 20) {
                            if let space = model.diskSpace {
                                DisplayFigure(value: ByteFormat.string(space.availableBytes), size: 60)
                                CapacityRail(usedFraction: space.usedFraction, height: 12)
                            } else {
                                Aside(text: model.diskError ?? "reading disk space")
                            }
                        }
                        VStack(spacing: 0) {
                            GridCell(label: "reclaimable") {
                                Text(model.lastScanDate == nil ? "—" : ByteFormat.string(model.totalReclaimableBytes)).font(Theme.title(24))
                                Text("safe now: \(ByteFormat.string(model.safeReclaimableBytes))").font(Theme.mono(11)).foregroundStyle(Theme.graphite)
                            }
                            GridCell(label: "last scan") {
                                Text(model.lastScanDate.map { $0.formatted(.relative(presentation: .named)) } ?? "never").font(Theme.body(14, weight: .semibold))
                                scanButton
                            }
                        }
                        .frame(width: 260)
                    }
                    if model.isScanning {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressLine(fraction: model.scanFraction)
                            MonoLabel(model.scanLabel, size: 9)
                        }
                        .padding(14)
                        .overlay(Rectangle().strokeBorder(Theme.rule, lineWidth: Theme.hairline))
                    }
                    if model.lastScanDate == nil && !model.isScanning {
                        SheetEmptyState(title: "No scan yet", detail: "scan to see what can be reclaimed; nothing is deleted until you review and confirm")
                            .padding(.top, 18)
                    } else if totals.isEmpty && !model.isScanning {
                        SheetEmptyState(title: "Nothing to clean", detail: "no caches or stale project folders worth cleaning were found")
                            .padding(.top, 18)
                    } else {
                        categories
                    }
                }
                .padding(18)
            }
        }
    }

    private var scanButton: some View {
        Group {
            if model.isScanning {
                Button("Cancel scan") { model.cancelScan() }.buttonStyle(.sheet(.secondary))
            } else {
                Button(model.lastScanDate == nil ? "Scan" : "Rescan") { model.startScan() }
                    .buttonStyle(.sheet(.primary))
                    .keyboardShortcut("r", modifiers: .command)
            }
        }
    }

    private var categories: some View {
        let maxBytes = max(1, totals.map(\.bytes).max() ?? 1)
        return GridCell(label: "reclaimable by category", caption: "click a row to review") {
            VStack(spacing: 0) {
                ForEach(totals) { item in
                    Button {
                        model.mainSection = item.category == .projectArtifacts ? .artifacts : .clean
                    } label: {
                        HStack(spacing: 14) {
                            Text(item.category.displayName).font(Theme.body(13)).frame(width: 170, alignment: .leading)
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Rule(color: Theme.faint).frame(maxHeight: .infinity, alignment: .center)
                                    Rectangle().fill(Theme.ink)
                                        .frame(width: max(2, proxy.size.width * CGFloat(item.bytes) / CGFloat(maxBytes)), height: 6)
                                }
                            }
                            .frame(height: 10)
                            Text(ByteFormat.string(item.bytes)).font(Theme.mono(12)).frame(width: 80, alignment: .trailing)
                        }
                        .padding(.vertical, 9)
                        .overlay(alignment: .bottom) { Rule(color: Theme.faint) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.category.displayName), \(ByteFormat.string(item.bytes))")
                }
            }
        }
        .padding(.top, 18)
    }
}
