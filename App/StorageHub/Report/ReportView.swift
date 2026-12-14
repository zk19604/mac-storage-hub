import Charts
import StorageHubCore
import SwiftUI

/// Weekly report, laid out like one printed sheet: headline numeral, then hairline-separated sections.
struct ReportView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let history = model.history
        SheetPage(parts: ["weekly", "report"], trailing: history.report.map { "\($0.start) → \($0.end)" }) {
            VStack(spacing: 0) {
                toolbar(history)
                if let report = history.report {
                    ScrollView { ReportSheet(report: report, calendar: history.calendar).padding(18) }
                } else {
                    Spacer()
                    ProgressView().controlSize(.small)
                    Spacer()
                }
            }
        }
        .frame(minWidth: 720, minHeight: 620)
        .task { if history.report == nil { await history.loadReport() } }
        .preferredColorScheme(model.settings.appearance.colorScheme)
    }

    private func toolbar(_ history: HistoryModel) -> some View {
        HStack(spacing: 8) {
            Button { history.showPreviousWeek() } label: { Text("← Previous") }
                .buttonStyle(.sheet(.secondary))
                .keyboardShortcut(.leftArrow, modifiers: [.command])
            Button { history.showNextWeek() } label: { Text("Next →") }
                .buttonStyle(.sheet(.secondary))
                .disabled(!history.canShowNextWeek)
                .keyboardShortcut(.rightArrow, modifiers: [.command])
            Button("This week") { history.showLatestWeek() }.buttonStyle(.sheet(.quiet))
            Spacer()
            Aside(text: "history only accumulates while StorageHub runs")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rule() }
    }
}

struct ReportSheet: View {
    let report: WeeklyReport
    let calendar: Calendar

    private func date(_ day: DayKey) -> Date {
        calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)) ?? Date()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headline
            HStack(alignment: .top, spacing: 0) {
                GridCell(label: "free space", caption: "GB · daily", fillHeight: true) { freeChart }
                GridCell(label: "memory", caption: "avg — / peak ‐ ‐", fillHeight: true) { memoryChart }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 0) {
                GridCell(label: "reclaimable by category", caption: "start → end", fillHeight: true) { categories }
                GridCell(label: "top apps", caption: "avg footprint", fillHeight: true) { apps }
            }
            .fixedSize(horizontal: false, vertical: true)
            GridCell(label: "insights", mark: !report.insights.filter { $0.severity == .warning }.isEmpty) { insights }
            HStack(spacing: 0) {
                GridCell(label: "thermal", fillHeight: true) {
                    Text(report.thermalElevatedDays == 0 ? "No hot days" : "\(report.thermalElevatedDays) days ran hot")
                        .font(Theme.mono(12))
                }
                GridCell(label: "security findings", fillHeight: true) {
                    Text(report.securityFindings == 0 ? "None new" : "\(report.securityFindings) new")
                        .font(Theme.mono(12))
                }
                GridCell(label: "days recorded", fillHeight: true) {
                    Text("\(report.summary.daysRecorded) of 7").font(Theme.mono(12))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headline: some View {
        let s = report.summary
        return HStack(alignment: .bottom, spacing: 0) {
            GridCell(label: "reclaimed this week", mark: true, padding: 18) {
                DisplayFigure(value: ByteFormat.string(s.bytesReclaimed), caption: "\(s.cleanCount) items · last week \(ByteFormat.string(s.previousBytesReclaimed))", size: 52)
            }
            VStack(spacing: 0) {
                GridCell(label: "free now") {
                    Text(s.freeEnd.map(ByteFormat.string) ?? "—").font(Theme.title(20))
                    if let start = s.freeStart, let end = s.freeEnd {
                        Text("\(end >= start ? "+" : "−")\(ByteFormat.string(abs(end - start))) this week").font(Theme.mono(11))
                            .foregroundStyle(Theme.graphite)
                    }
                }
                GridCell(label: "memory pressure") {
                    Text("\(s.pressureEvents) events").font(Theme.title(20))
                }
            }
            .frame(width: 240)
        }
    }

    private var freeChart: some View {
        Group {
            if report.freeSpace.isEmpty {
                Aside(text: "no free-space records")
            } else {
                Chart(report.freeSpace) { point in
                    LineMark(x: .value("Day", date(point.day), unit: .day), y: .value("Free", Double(point.value) / 1e9))
                        .foregroundStyle(Theme.ink)
                        .lineStyle(StrokeStyle(lineWidth: Theme.line))
                    PointMark(x: .value("Day", date(point.day), unit: .day), y: .value("Free", Double(point.value) / 1e9))
                        .foregroundStyle(Theme.ink).symbolSize(12)
                }
                .sheetChartStyle()
                .frame(height: 150)
                .accessibilityLabel("Free space per day")
                .accessibilityValue(report.freeSpace.map { "\($0.day): \(ByteFormat.string($0.value))" }.joined(separator: ", "))
            }
        }
    }

    private var memoryChart: some View {
        Group {
            if report.memoryAvg.isEmpty {
                Aside(text: "no memory records")
            } else {
                Chart {
                    ForEach(report.memoryAvg) { p in
                        LineMark(x: .value("Day", date(p.day), unit: .day), y: .value("GB", Double(p.value) / 1_073_741_824),
                                 series: .value("Series", "avg"))
                            .foregroundStyle(Theme.ink).lineStyle(StrokeStyle(lineWidth: Theme.line))
                    }
                    ForEach(report.memoryPeak) { p in
                        LineMark(x: .value("Day", date(p.day), unit: .day), y: .value("GB", Double(p.value) / 1_073_741_824),
                                 series: .value("Series", "peak"))
                            .foregroundStyle(Theme.graphite).lineStyle(StrokeStyle(lineWidth: Theme.line, dash: [3, 3]))
                    }
                }
                .sheetChartStyle()
                .frame(height: 150)
                .accessibilityLabel("Memory used per day, average and peak")
                .accessibilityValue(report.memoryAvg.map { "\($0.day): \(ByteFormat.memory(UInt64($0.value)))" }.joined(separator: ", "))
            }
        }
    }

    private var categories: some View {
        VStack(alignment: .leading, spacing: 8) {
            if report.categories.isEmpty { Aside(text: "run a scan to record categories") }
            let maxValue = max(1, report.categories.map { max($0.start, $0.end) }.max() ?? 1)
            ForEach(report.categories) { change in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(verbatim: ReportLabels.category(change.category)).font(Theme.body(12))
                        Spacer()
                        Text("\(ByteFormat.string(change.start)) → \(ByteFormat.string(change.end))").font(Theme.mono(11))
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Rectangle().strokeBorder(Theme.rule, lineWidth: Theme.hairline)
                                .frame(width: proxy.size.width * CGFloat(change.start) / CGFloat(maxValue))
                            Rectangle().fill(change.end - change.start >= 2_000_000_000 ? Theme.signal : Theme.ink)
                                .frame(width: proxy.size.width * CGFloat(change.end) / CGFloat(maxValue), height: 2)
                        }
                    }
                    .frame(height: 8)
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private var apps: some View {
        VStack(alignment: .leading, spacing: 0) {
            if report.topApps.isEmpty { Aside(text: "no app records") }
            ForEach(report.topApps) { app in
                HStack {
                    Text(verbatim: DisplayText.escaped(app.name)).font(Theme.body(12)).lineLimit(1).truncationMode(.tail)
                    Spacer()
                    Text("\(app.days)d").font(Theme.mono(11)).foregroundStyle(Theme.graphite)
                    Text(ByteFormat.memory(UInt64(app.avgBytes))).font(Theme.mono(12)).frame(width: 80, alignment: .trailing)
                }
                .padding(.vertical, 5)
                .overlay(alignment: .bottom) { Rule(color: Theme.faint) }
            }
        }
    }

    private var insights: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(report.insights) { insight in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    SeverityDots(level: insight.severity.rawValue + 1, label: ReportLabels.severity(insight.severity))
                        .frame(width: 34, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: insight.title).font(Theme.body(13, weight: .semibold))
                        Text(verbatim: insight.detail).font(Theme.body(12)).foregroundStyle(Theme.graphite)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                }
                .padding(.vertical, 8)
                .overlay(alignment: .bottom) { Rule(color: Theme.faint) }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

enum ReportLabels {
    static func category(_ raw: String) -> String {
        TargetCategory(rawValue: raw)?.displayName ?? DisplayText.escaped(raw)
    }

    static func severity(_ s: InsightSeverity) -> String {
        switch s {
        case .info: "info"
        case .notice: "notice"
        case .warning: "warning"
        }
    }
}

/// Severity by dot count plus a word; red only from three dots.
struct SeverityDots: View {
    let level: Int
    let label: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<max(1, min(4, level)), id: \.self) { _ in
                Circle().fill(level >= 3 ? Theme.signal : Theme.ink).frame(width: 4, height: 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(label)
    }
}

extension View {
    /// Axes and gridlines in faint hairlines, mono labels; no fills or legends.
    func sheetChartStyle() -> some View {
        chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: Theme.hairline)).foregroundStyle(Theme.faint)
                AxisValueLabel(format: .dateTime.weekday(.narrow)).font(Theme.mono(9)).foregroundStyle(Theme.graphite)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: Theme.hairline)).foregroundStyle(Theme.faint)
                AxisValueLabel().font(Theme.mono(9)).foregroundStyle(Theme.graphite)
            }
        }
        .chartLegend(.hidden)
    }
}
