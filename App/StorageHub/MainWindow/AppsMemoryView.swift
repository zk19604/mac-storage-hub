import Charts
import StorageHubCore
import SwiftUI

/// A row in the Apps table: an app group, the "System & background" section, a background
/// executable group, or a single process. Flat value type so Table can sort it by key path.
struct AppRow: Identifiable, Hashable {
    enum Kind: Hashable { case group, section, process }

    let id: String
    let kind: Kind
    let groupID: String?
    let name: String
    let bundlePath: String?
    /// What "Reveal in Finder" shows.
    let revealPath: String?
    let footprint: UInt64
    let cpu: Double
    let uptime: TimeInterval
    /// Seconds since last frontmost. -1 frontmost now, +infinity unknown or not applicable.
    let lastUsed: TimeInterval
    let processCount: Int
    let badge: String?
    var children: [AppRow]?
}

/// Sendable column sort for the Apps table (KeyPathComparator's key paths aren't Sendable).
struct AppRowComparator: SortComparator, Hashable {
    enum Field: Hashable, Sendable { case name, memory, cpu, uptime, lastUsed }

    var field: Field
    var order: SortOrder = .forward

    func compare(_ a: AppRow, _ b: AppRow) -> ComparisonResult {
        let result: ComparisonResult = switch field {
        case .name: a.name.localizedStandardCompare(b.name)
        case .memory: Self.compare(a.footprint, b.footprint)
        case .cpu: Self.compare(a.cpu, b.cpu)
        case .uptime: Self.compare(a.uptime, b.uptime)
        case .lastUsed: Self.compare(a.lastUsed, b.lastUsed)
        }
        return order == .forward ? result : result.reversed
    }

    private static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
    }
}

private extension ComparisonResult {
    var reversed: ComparisonResult {
        switch self {
        case .orderedAscending: .orderedDescending
        case .orderedDescending: .orderedAscending
        case .orderedSame: .orderedSame
        }
    }
}

struct AppsMemoryView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var selection: Set<AppRow.ID> = []
    @State private var sortOrder = [AppRowComparator(field: .memory, order: .reverse)]
    @State private var forceQuitTarget: ProcessGroup?

    private static let gib = Double(1 << 30)

    /// What VoiceOver reads for the chart: the trend in words, since the line itself says nothing.
    static func chartSummary(_ used: [UInt64], total: UInt64) -> String {
        guard let last = used.last, let peak = used.max(), let low = used.min() else { return "No samples yet" }
        return "Now \(ByteFormat.memory(last)) of \(ByteFormat.memory(total)); lowest \(ByteFormat.memory(low)), highest \(ByteFormat.memory(peak))"
    }

    var body: some View {
        let memory = model.memory
        SheetPage(parts: ["apps", "memory"]) {
            header(memory)
                .padding(20)
            Rule()
            if !memory.suggestions.isEmpty {
                suggestions(memory)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                Rule()
            }
            table(memory)
            Rule()
            footer(memory)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search apps and processes")
        .forceQuitConfirmation($forceQuitTarget, memory: memory)
        .background(WindowVisibilityReporter { model.memory.setVisible(.mainWindow, $0) })
    }

    // MARK: - Header

    @ViewBuilder
    private func header(_ memory: MemoryModel) -> some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .leading, spacing: 8) {
                if let stats = memory.memory {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        DisplayFigure(value: MemoryFormat.bytes(stats.usedBytes), size: 40)
                        MonoLabel("used of \(MemoryFormat.bytes(stats.totalBytes))", size: 10)
                    }
                    HStack(spacing: 12) {
                        PressureMark(pressure: memory.pressure)
                        if stats.swapUsedBytes > 0 {
                            Text("Swap \(MemoryFormat.bytes(stats.swapUsedBytes)) used")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    MemoryBar(memory: stats)
                } else {
                    Text("Reading memory…").foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 380, alignment: .leading)
            chart(memory.stats)
        }
    }

    @ViewBuilder
    private func chart(_ stats: MemoryStats) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                MonoLabel("last hour", size: 9)
                Spacer()
                if stats.timeline.count > 1 {
                    Text("avg \(MemoryFormat.bytes(stats.avgUsedBytes)) · peak \(MemoryFormat.bytes(stats.peakUsedBytes))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if stats.timeline.count > 1 {
                let total = Double(stats.totalBytes) / Self.gib
                Chart {
                    ForEach(stats.timeline) { point in
                        LineMark(x: .value("Time", point.date), y: .value("Used", Double(point.usedBytes) / Self.gib))
                            .lineStyle(StrokeStyle(lineWidth: 0.9))
                            .foregroundStyle(Theme.ink)
                    }
                    RuleMark(y: .value("Total", total))
                        .lineStyle(StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                        .foregroundStyle(Theme.rule)
                }
                .chartYScale(domain: 0...max(total, 1))
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.faint)
                        AxisValueLabel { Text("\(value.as(Double.self).map { Int($0) } ?? 0) GB").font(.caption2.monospaced()) }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .minute, count: 15)) { _ in
                        AxisValueLabel(format: .dateTime.hour().minute()).font(.caption2.monospaced())
                    }
                }
                .frame(height: 110)
                .accessibilityLabel("Memory used over the last hour")
                .accessibilityValue(Self.chartSummary(stats.timeline.map(\.usedBytes), total: stats.totalBytes))
            } else {
                Text("The chart fills in as samples arrive over the next hour.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 110, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Suggestions

    @ViewBuilder
    private func suggestions(_ memory: MemoryModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SignalMark(size: 9)
                MonoLabel("suggested to quit", size: 9, color: Theme.ink)
                Spacer()
                Text("Heuristic: memory, time since last used, uptime, CPU").font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(memory.suggestions.prefix(5)) { suggestion in
                HStack {
                    Text(suggestion.isRunaway ? "··· " : "· ").foregroundStyle(.secondary)
                        + Text(verbatim: DisplayText.escaped(suggestion.reason))
                    Spacer()
                    if let group = memory.group(suggestion.groupID) {
                        QuitControl(memory: memory, group: group) { forceQuitTarget = $0 }
                    }
                }
            }
        }
        .padding(10)
        .overlay(Rectangle().strokeBorder(Theme.ink, lineWidth: Theme.line))
    }

    // MARK: - Table

    @ViewBuilder
    private func table(_ memory: MemoryModel) -> some View {
        let rows = sorted(filtered(buildRows(memory)))
        Table(rows, children: \.children, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", sortUsing: AppRowComparator(field: .name)) { row in
                HStack(spacing: 6) {
                    if let path = row.bundlePath {
                        Image(nsImage: memory.icon(forBundle: path))
                            .resizable().frame(width: 16, height: 16)
                            .saturation(0)
                    } else {
                        Image(systemName: row.kind == .section ? "gearshape.2" : "terminal")
                            .symbolRenderingMode(.monochrome)
                            .fontWeight(.thin)
                            .frame(width: 16)
                    }
                    Text(verbatim: row.name).lineLimit(1)
                    if row.kind != .process, row.processCount > 1 {
                        Text("\(row.processCount)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            .width(min: 180, ideal: 260)
            TableColumn("Memory", sortUsing: AppRowComparator(field: .memory, order: .reverse)) { row in
                Text(MemoryFormat.bytes(row.footprint)).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 90)
            TableColumn("CPU", sortUsing: AppRowComparator(field: .cpu, order: .reverse)) { row in
                Text(MemoryFormat.cpu(row.cpu)).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 50, ideal: 60)
            TableColumn("Uptime", sortUsing: AppRowComparator(field: .uptime, order: .reverse)) { row in
                Text(row.kind == .section ? "" : DurationFormat.compact(row.uptime)).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 60, ideal: 70)
            TableColumn("Last used", sortUsing: AppRowComparator(field: .lastUsed)) { row in
                Text(lastUsedLabel(row.lastUsed)).monospacedDigit().foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 80)
            TableColumn("") { row in
                HStack(spacing: 8) {
                    if let badge = row.badge {
                        Text(badge).font(.caption)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .overlay(Rectangle().strokeBorder(Theme.ink, lineWidth: Theme.hairline))
                    }
                    Spacer(minLength: 0)
                    // Only apps that can be asked to quit: not Finder, Dock, StorageHub or background processes.
                    if row.kind == .group, let id = row.groupID, let group = memory.group(id),
                       memory.canQuit(group) || memory.quitStates[id] != nil {
                        QuitControl(memory: memory, group: group) { forceQuitTarget = $0 }
                    }
                }
            }
            .width(min: 150, ideal: 170)
        }
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: AppRow.ID.self) { ids in
            if let id = ids.first, let row = find(id, in: rows) {
                contextMenu(for: row, memory: memory)
            }
        }
        .overlay {
            if memory.snapshot == nil {
                ProgressView()
            } else if rows.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for row: AppRow, memory: MemoryModel) -> some View {
        if row.kind == .group, let groupID = row.groupID, let group = memory.group(groupID) {
            Button("Quit \(DisplayText.escaped(group.displayName))") { memory.quit(groupID) }
                .disabled(!memory.canQuit(group) || memory.quitStates[groupID] != nil)
            if group.isRegularApp {
                Button("Never Suggest Quitting \(DisplayText.escaped(group.displayName))") { memory.neverSuggest(group) }
            }
            Rule()
        }
        if let path = row.revealPath {
            Button("Reveal in Finder") { memory.reveal(path) }
        }
    }

    private func lastUsedLabel(_ seconds: TimeInterval) -> String {
        if seconds < 0 { return "now" }
        if seconds.isInfinite { return "" }
        return DurationFormat.ago(seconds)
    }

    // MARK: - Rows

    private func buildRows(_ memory: MemoryModel) -> [AppRow] {
        guard let snapshot = memory.snapshot else { return [] }
        let now = snapshot.date

        func processRows(_ group: ProcessGroup) -> [AppRow]? {
            guard group.processCount > 1 else { return nil }
            return group.processes.map { p in
                AppRow(id: "pid:\(p.key.pid):\(p.key.startTime)", kind: .process, groupID: group.id, name: DisplayText.escaped(p.name),
                       bundlePath: nil, revealPath: p.path, footprint: p.footprintBytes, cpu: p.cpuPercent,
                       uptime: now.timeIntervalSince(p.startDate), lastUsed: .infinity, processCount: 1, badge: nil)
            }
        }

        func groupRow(_ group: ProcessGroup) -> AppRow {
            let suggestion = memory.suggestion(for: group.id)
            let lastUsed: TimeInterval = group.isFrontmost ? -1
                : group.lastFrontmost.map { now.timeIntervalSince($0) } ?? .infinity
            return AppRow(
                id: group.id, kind: .group, groupID: group.id, name: DisplayText.escaped(group.displayName), bundlePath: group.bundlePath,
                revealPath: group.bundlePath ?? group.processes.first?.path, footprint: group.footprintBytes,
                cpu: group.cpuPercent, uptime: now.timeIntervalSince(group.launchDate ?? group.startDate),
                lastUsed: lastUsed, processCount: group.processCount,
                badge: suggestion.map { $0.isRunaway ? "high CPU" : "could quit" },
                children: processRows(group))
        }

        let apps = snapshot.groups.filter { $0.kind == .app }.map(groupRow)
        let background = snapshot.groups.filter { $0.kind == .background }.map(groupRow)
        guard !background.isEmpty else { return apps }
        let section = AppRow(
            id: "section:background", kind: .section, groupID: nil, name: "System & background", bundlePath: nil,
            revealPath: nil, footprint: background.reduce(0) { total, row in
                let (sum, overflow) = total.addingReportingOverflow(row.footprint)
                return overflow ? UInt64.max : sum
            }, cpu: background.reduce(0) { $0 + $1.cpu },
            uptime: 0, lastUsed: .infinity, processCount: background.reduce(0) { $0 + $1.processCount }, badge: nil,
            children: background)
        return apps + [section]
    }

    private func filtered(_ rows: [AppRow]) -> [AppRow] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return rows }
        return rows.compactMap { row in
            if row.name.localizedCaseInsensitiveContains(needle) { return row }
            guard let children = row.children else { return nil }
            let kept = filtered(children)
            guard !kept.isEmpty else { return nil }
            var copy = row
            copy.children = kept
            return copy
        }
    }

    private func sorted(_ rows: [AppRow]) -> [AppRow] {
        rows.sorted(using: sortOrder).map { row in
            var copy = row
            copy.children = row.children.map(sorted)
            return copy
        }
    }

    private func find(_ id: AppRow.ID, in rows: [AppRow]) -> AppRow? {
        for row in rows {
            if row.id == id { return row }
            if let hit = row.children.flatMap({ find(id, in: $0) }) { return hit }
        }
        return nil
    }

    // MARK: - Footer

    @ViewBuilder
    private func footer(_ memory: MemoryModel) -> some View {
        HStack(spacing: 12) {
            if let snapshot = memory.snapshot {
                Text("\(snapshot.processCount) processes")
                if snapshot.inaccessibleCount > 0 {
                    Text("\(snapshot.inaccessibleCount) could not be inspected")
                        .help("Processes may be unavailable due to permissions, exiting during a sample, or invalid metadata. "
                              + "They are included in the totals above.")
                }
            }
            Spacer()
            if let own = memory.ownGroup {
                Text("StorageHub itself: \(MemoryFormat.bytes(own.footprintBytes)), \(MemoryFormat.cpu(own.stats.recentCPUPercent)) CPU (5-min avg)")
            }
            if let interval = memory.currentInterval {
                Text("every \(Int(interval)) s")
            }
        }
        .font(Theme.mono(10))
        .foregroundStyle(Theme.graphite)
    }
}
