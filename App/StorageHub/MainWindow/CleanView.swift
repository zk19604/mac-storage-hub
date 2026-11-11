import StorageHubCore
import SwiftUI

struct CleanView: View {
    @Environment(AppModel.self) private var model
    @State private var showAllCaches = false
    private static let cacheRowLimit = 25

    var body: some View {
        VStack(spacing: 0) {
            List {
                if model.needsFullDiskAccess {
                    fdaBanner
                }
                if model.lastScanDate == nil {
                    ContentUnavailableView("Scan first", systemImage: "magnifyingglass",
                                           description: Text("Run a scan from Overview to see what can be cleaned."))
                }
                ForEach(TargetCategory.allCases.filter { $0 != .projectArtifacts }, id: \.self) { category in
                    let rows = rows(in: category)
                    if !rows.isEmpty {
                        Section(category.displayName) {
                            ForEach(rows, id: \.id) { TargetRow(target: $0) }
                            if category == .system, cacheOverflow > 0, !showAllCaches {
                                Button("Show \(cacheOverflow) more app caches") { showAllCaches = true }
                                    .buttonStyle(.link)
                            }
                        }
                    }
                }
            }
            Divider()
            footer
        }
        .navigationTitle("Clean")
    }

    private func rows(in category: TargetCategory) -> [CleanupTarget] {
        let all = model.targets.filter { $0.category == category && shouldShow($0) }
            .sorted { (model.scan(for: $0)?.bytes ?? 0) > (model.scan(for: $1)?.bytes ?? 0) }
        guard category == .system, !showAllCaches else { return all }
        let caches = all.filter { $0.id.hasPrefix("user_library_caches.") }
        let others = all.filter { !$0.id.hasPrefix("user_library_caches.") }
        return others + caches.prefix(Self.cacheRowLimit)
    }

    private var cacheOverflow: Int {
        let count = model.targets.filter { $0.id.hasPrefix("user_library_caches.") && shouldShow($0) }.count
        return max(0, count - Self.cacheRowLimit)
    }

    /// Hide targets that are simply absent and empty; keep ones that explain a problem (Docker not running, needs access).
    private func shouldShow(_ target: CleanupTarget) -> Bool {
        guard let scan = model.scan(for: target) else { return false }
        switch scan.state {
        case .ok: return scan.bytes > 0 || scan.detail != nil
        case .notFound: return false
        default: return true
        }
    }

    private var fdaBanner: some View {
        HStack {
            Image(systemName: "lock.shield").foregroundStyle(.orange)
            Text("Some locations need Full Disk Access to be measured.")
            Spacer()
            Button("Grant access…") { model.openFullDiskAccessSettings() }
        }
        .padding(8)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private var footer: some View {
        HStack {
            Text("Selected: \(ByteFormat.string(model.selectedBytes))").font(.headline)
            if model.selectionCount > 0 {
                Text("(\(model.selectionCount) items)").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Review & Clean…") { model.prepareSelectionPlan() }
                .buttonStyle(.borderedProminent)
                .disabled(model.selectionCount == 0 || model.isPreparingPlan || model.isCleaning)
        }
        .padding(12)
    }
}

private struct TargetRow: View {
    @Environment(AppModel.self) private var model
    let target: CleanupTarget
    @State private var showInfo = false

    var body: some View {
        let scan = model.scan(for: target)
        HStack(spacing: 10) {
            if target.risk == .manual {
                Image(systemName: "eye").foregroundStyle(.secondary).frame(width: 20)
            } else {
                Toggle("", isOn: Binding(
                    get: { model.selectedTargetIDs.contains(target.id) },
                    set: { on in
                        if on { model.selectedTargetIDs.insert(target.id) } else { model.selectedTargetIDs.remove(target.id) }
                    }))
                    .labelsHidden()
                    .disabled(!model.isSelectable(target))
                    .accessibilityLabel("Select \(target.name)")
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(DisplayText.escaped(target.name))
                if let note = note(for: scan) {
                    Text(DisplayText.escaped(note)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            RiskBadge(risk: target.risk)
            Text(sizeText(scan))
                .monospacedDigit()
                .frame(minWidth: 70, alignment: .trailing)

            if target.risk == .manual, let path = scan?.resolvedPaths.first {
                Button("Reveal in Finder") { model.reveal(path) }
                    .buttonStyle(.link)
            }
            if scan?.state == .needsFullDiskAccess {
                Button("Grant access…") { model.openFullDiskAccessSettings() }.buttonStyle(.link)
            }
            Button { showInfo.toggle() } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("About \(target.name)")
                .popover(isPresented: $showInfo) { info(scan) }
        }
        .padding(.vertical, 2)
    }

    private func sizeText(_ scan: TargetScan?) -> String {
        guard let scan else { return "" }
        switch scan.state {
        case .ok: return scan.bytes == 0 && scan.detail != nil ? "" : ByteFormat.string(scan.bytes)
        case .needsFullDiskAccess: return scan.bytes > 0 ? "≥ \(ByteFormat.string(scan.bytes))" : "--"
        default: return "--"
        }
    }

    private func note(for scan: TargetScan?) -> String? {
        guard let scan else { return nil }
        switch scan.state {
        case .ok:
            if target.risk == .review { return scan.detail ?? "Review before cleaning" }
            return scan.detail
        case .needsFullDiskAccess: return "Needs Full Disk Access"
        case .unavailable(let why): return why
        case .notFound(let why): return why
        case .failed(let why): return "Couldn't measure: \(why)"
        }
    }

    private func info(_ scan: TargetScan?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(DisplayText.escaped(target.name)).font(.headline)
            Text(DisplayText.escaped(target.explanation))
            if target.risk == .review {
                Label("Review tier: opt in deliberately. Items go to the Trash by default.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            if let paths = scan?.resolvedPaths, !paths.isEmpty {
                Divider()
                ForEach(paths, id: \.self) { Text(DisplayText.escaped($0.path)).font(.caption.monospaced()).textSelection(.enabled) }
            }
            Text("ID: \(target.id)").font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 380, alignment: .leading)
    }
}
