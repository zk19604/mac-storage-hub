import StorageHubCore
import SwiftUI

/// Stacked bar of system memory. Monochrome per DESIGN.md: parts differ by tone and are named in the legend.
struct MemoryBar: View {
    let memory: SystemMemorySnapshot
    var showLegend = true

    struct Part: Identifiable {
        let name: String
        let bytes: UInt64
        let opacity: Double
        var id: String { name }
    }

    private var parts: [Part] {
        [
            Part(name: "Apps", bytes: memory.appBytes, opacity: 0.9),
            Part(name: "Wired", bytes: memory.wiredBytes, opacity: 0.65),
            Part(name: "Compressed", bytes: memory.compressedBytes, opacity: 0.4),
            Part(name: "Cached files", bytes: memory.cachedFilesBytes, opacity: 0.15),
            Part(name: "Free", bytes: memory.freeBytes, opacity: 0),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(parts) { part in
                        Rectangle()
                            .fill(Theme.ink.opacity(part.opacity))
                            .frame(width: proxy.size.width * fraction(part.bytes))
                    }
                }
                .overlay(Rectangle().strokeBorder(Theme.rule, lineWidth: Theme.hairline))
            }
            .frame(height: 8)
            if showLegend {
                legend
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Memory")
        .accessibilityValue(parts.map { "\($0.name) \(MemoryFormat.bytes($0.bytes))" }.joined(separator: ", "))
    }

    /// One line when it fits, otherwise two; entries are never truncated.
    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { ForEach(parts) { legendItem($0) } }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) { ForEach(parts.prefix(3)) { legendItem($0) } }
                HStack(spacing: 12) { ForEach(parts.dropFirst(3)) { legendItem($0) } }
            }
        }
    }

    private func legendItem(_ part: Part) -> some View {
        HStack(spacing: 4) {
            Rectangle()
                .fill(Theme.ink.opacity(part.opacity))
                .overlay(Rectangle().strokeBorder(Theme.rule, lineWidth: Theme.hairline))
                .frame(width: 8, height: 8)
            Text(part.name).foregroundStyle(Theme.graphite)
            Text(MemoryFormat.bytes(part.bytes)).monospacedDigit()
        }
        .font(.caption)
        .fixedSize()
    }

    private func fraction(_ bytes: UInt64) -> CGFloat {
        memory.totalBytes > 0 ? CGFloat(Double(bytes) / Double(memory.totalBytes)) : 0
    }
}

/// Memory pressure as glyph and word, never color.
struct PressureMark: View {
    let pressure: MemoryPressure

    private var glyph: String {
        switch pressure {
        case .normal: "○"
        case .warning: "◐"
        case .critical: "●"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(glyph)
            Text("pressure \(pressure.label)")
        }
        .font(Theme.label(10))
        .textCase(.uppercase)
        .foregroundStyle(pressure == .normal ? Theme.graphite : (pressure == .critical ? Theme.signal : Theme.ink))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Memory pressure \(pressure.label)")
    }
}

/// Quit button with its in-flight states. Force quit is never offered directly: it's a separate
/// confirmation hosted by the parent view (`onForceQuit`), and only after a graceful quit timed out.
/// Takes the model directly: Table cells are separate hosting views and don't reliably inherit
/// the environment (reading it there crashed).
struct QuitControl: View {
    let memory: MemoryModel
    let group: ProcessGroup
    let onForceQuit: (ProcessGroup) -> Void

    var body: some View {
        Group {
            switch memory.quitStates[group.id] {
            case .quitting:
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("Quitting…").foregroundStyle(Theme.graphite)
                }
            case .stillRunning:
                Button("Force Quit…") { onForceQuit(group) }
                    .buttonStyle(.sheet(.primary))
                    .help("\(DisplayText.escaped(group.displayName)) is still running, maybe waiting on a save dialog.")
            case .failed(let message):
                Button("Couldn't quit") { memory.dismissQuitError(group.id) }
                    .buttonStyle(.sheet(.quiet))
                    .help(message)
            case nil:
                Button("Quit") { memory.quit(group.id) }
                    .buttonStyle(.sheet(.secondary))
                    .disabled(!memory.canQuit(group))
                    .help(memory.canQuit(group) ? "Ask \(DisplayText.escaped(group.displayName)) to quit. It can still ask you to save." : "")
            }
        }
        .font(.callout)
        .controlSize(.small)
    }
}

extension View {
    /// The confirmation for a force quit. Cancel is the default button, per DESIGN.md.
    func forceQuitConfirmation(_ target: Binding<ProcessGroup?>, memory: MemoryModel) -> some View {
        alert(
            "Force quit \(target.wrappedValue.map { DisplayText.escaped($0.displayName) } ?? "app")?",
            isPresented: Binding(get: { target.wrappedValue != nil }, set: { if !$0 { target.wrappedValue = nil } }),
            presenting: target.wrappedValue
        ) { group in
            Button("Cancel", role: .cancel) { memory.cancelForceQuit(group.id) }
                .keyboardShortcut(.defaultAction)
            Button("Force Quit \(DisplayText.escaped(group.displayName))", role: .destructive) { memory.forceQuit(group.id) }
        } message: { group in
            Text("\(DisplayText.escaped(group.displayName)) didn't quit within 10 seconds. It may be waiting for you to save. "
                 + "Force quitting closes it immediately and any unsaved work will be lost.")
        }
    }
}

enum MemoryFormat {
    /// Memory in binary units, matching Activity Monitor ("1.80 GB" there is GiB).
    static func bytes(_ value: UInt64) -> String { ByteFormat.memory(value) }

    static func cpu(_ percent: Double) -> String {
        guard percent.isFinite, percent >= 0 else { return "—" }
        return percent < 0.05 ? "0%" : percent < 10 ? String(format: "%.1f%%", percent) : "\(Int(min(1_000_000, percent).rounded()))%"
    }
}
