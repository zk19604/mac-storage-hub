import AppKit
import StorageHubCore
import SwiftUI

struct CleanView: View {
    @Environment(AppModel.self) private var model
    @State private var showAllCaches = false
    private static let cacheRowLimit = 25

    var body: some View {
        SheetPage(parts: ["clean", "caches", "projects"]) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.needsFullDiskAccess {
                        SheetBanner(text: "Some locations need Full Disk Access to be measured.") {
                            Button("Grant access") { model.openFullDiskAccessSettings() }.buttonStyle(.sheet(.primary))
                        }
                        .padding(.bottom, 14)
                    }
                    if model.lastScanDate == nil {
                        SheetEmptyState(title: "Scan first", detail: "run a scan from Overview to see what can be cleaned")
                    }
                    projectsSection
                    ForEach(TargetCategory.allCases.filter { $0 != .projectArtifacts }, id: \.self) { category in
                        let rows = rows(in: category)
                        if !rows.isEmpty {
                            GridCell(label: category.displayName, caption: ByteFormat.string(rows.reduce(0) { $0 + (model.scan(for: $1)?.bytes ?? 0) })) {
                                VStack(spacing: 0) {
                                    ForEach(rows, id: \.id) { TargetRow(target: $0) }
                                    if category == .system, cacheOverflow > 0, !showAllCaches {
                                        Button("Show \(cacheOverflow) more app caches") { showAllCaches = true }
                                            .buttonStyle(.sheet(.quiet))
                                            .padding(.top, 6)
                                    }
                                }
                            }
                            .padding(.bottom, -Theme.hairline)
                        }
                    }
                }
                .padding(18)
            }
            footer
        }
        .task { await model.projects.refreshIfStale() }
    }

    /// Build output in tracked projects. These used to live only under Projects › Clean up, so projects added
    /// there never showed up here, where people actually clean.
    @ViewBuilder private var projectsSection: some View {
        let byProject = Dictionary(grouping: model.artifacts.filter { $0.bytes > 0 }, by: { model.projects.owner(of: $0) })
        let groups = byProject
            .map { owner, items in (owner: owner, items: items.sorted { $0.bytes > $1.bytes }, bytes: items.reduce(0) { $0 + $1.bytes }) }
            .sorted { $0.bytes > $1.bytes }
        if !groups.isEmpty {
            GridCell(label: "Projects", caption: ByteFormat.string(groups.reduce(0) { $0 + $1.bytes })) {
                HStack {
                    Aside(text: "build output in your tracked projects · review tier, never pre-selected")
                    Spacer()
                    Button("Select all stale") { model.selectAllStaleArtifacts() }
                        .buttonStyle(.sheet(.secondary))
                        .disabled(!model.artifacts.contains(where: \.isStale))
                    Button("Manage projects") { model.mainSection = .artifacts }.buttonStyle(.sheet(.quiet))
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.owner.path) { group in
                        HStack(spacing: 8) {
                            Text(verbatim: DisplayText.escaped(group.owner.lastPathComponent)).font(Theme.title(13))
                            if group.items.allSatisfy(\.isStale) { StaleBadge() }
                            Spacer()
                            Text(ByteFormat.string(group.bytes)).font(Theme.mono(11)).foregroundStyle(Theme.graphite)
                        }
                        .padding(.top, 10)
                        ForEach(group.items) { ArtifactRow(artifact: $0) }
                    }
                }
            }
            .padding(.bottom, -Theme.hairline)
        } else if model.lastScanDate != nil && model.settings.projectRoots.isEmpty {
            SheetBanner(text: "Project build output (node_modules, .next, virtualenvs) shows here once you add projects.", mark: false) {
                Button("Find projects") { model.mainSection = .artifacts }.buttonStyle(.sheet(.secondary))
            }
            .padding(.bottom, 14)
        }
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

    private var footer: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                MonoLabel("selected", size: 9)
                Text(ByteFormat.string(model.selectedBytes)).font(Theme.title(20))
            }
            if model.selectionCount > 0 {
                Text("\(model.selectionCount) items").font(Theme.mono(11)).foregroundStyle(Theme.graphite)
            }
            Spacer()
            Aside(text: "nothing is removed until you confirm the preview")
            Button("Review & clean") { model.prepareSelectionPlan() }
                .buttonStyle(.sheetPrimary)
                .disabled(model.selectionCount == 0 || model.isPreparingPlan || model.isCleaning)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Theme.sheet)
        .overlay(alignment: .top) { Rule() }
    }
}

private struct TargetRow: View {
    @Environment(AppModel.self) private var model
    let target: CleanupTarget
    @State private var showInfo = false

    var body: some View {
        let scan = model.scan(for: target)
        let unavailable = scan.map { $0.state != .ok } ?? true
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if target.risk == .manual {
                Image(systemName: "eye").font(.system(size: 11, weight: .light)).frame(width: 14).foregroundStyle(Theme.graphite)
                    .accessibilityHidden(true)
            } else {
                SheetCheckbox(isOn: Binding(
                    get: { model.selectedTargetIDs.contains(target.id) },
                    set: { on in
                        if on { model.selectedTargetIDs.insert(target.id) } else { model.selectedTargetIDs.remove(target.id) }
                    }), label: "Select \(DisplayText.escaped(target.name))")
                    .disabled(!model.isSelectable(target))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: DisplayText.escaped(target.name)).font(Theme.body(13))
                    .foregroundStyle(unavailable ? Theme.graphite : Theme.ink)
                if let note = note(for: scan) {
                    Text(verbatim: DisplayText.escaped(note)).font(Theme.body(11)).foregroundStyle(Theme.graphite)
                }
                if let command = model.manualCommand(for: target), scan?.state == .ok, (scan?.bytes ?? 0) > 0 {
                    // Measured but not cleanable from here: say how, rather than letting it inflate "selected".
                    Text(verbatim: "not cleaned by StorageHub · run `\(command)` in Terminal")
                        .font(Theme.mono(10)).foregroundStyle(Theme.graphite).textSelection(.enabled)
                }
            }
            Spacer()
            if let command = model.manualCommand(for: target), scan?.state == .ok, (scan?.bytes ?? 0) > 0 {
                Button("Copy command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
                .buttonStyle(.sheet(.quiet))
            }
            if target.risk == .manual, let path = scan?.resolvedPaths.first {
                Button("Reveal") { model.reveal(path) }.buttonStyle(.sheet(.quiet))
            }
            if scan?.state == .needsFullDiskAccess {
                Button("Grant access") { model.openFullDiskAccessSettings() }.buttonStyle(.sheet(.quiet))
            }
            RiskBadge(risk: target.risk).frame(width: 96, alignment: .leading)
            Text(sizeText(scan)).font(Theme.mono(12)).frame(minWidth: 76, alignment: .trailing)
            Button { showInfo.toggle() } label: { Image(systemName: "info.circle").font(.system(size: 11, weight: .light)) }
                .buttonStyle(.plain)
                .accessibilityLabel("About \(DisplayText.escaped(target.name))")
                .popover(isPresented: $showInfo) { info(scan) }
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            // Unavailable rows get a dashed rule, per DESIGN.md.
            if unavailable {
                Rectangle().stroke(Theme.rule, style: StrokeStyle(lineWidth: Theme.hairline, dash: [3, 3])).frame(height: Theme.hairline)
            } else {
                Rule(color: Theme.faint)
            }
        }
    }

    private func sizeText(_ scan: TargetScan?) -> String {
        guard let scan else { return "" }
        switch scan.state {
        case .ok: return scan.bytes == 0 && scan.detail != nil ? "" : ByteFormat.string(scan.bytes)
        case .needsFullDiskAccess: return scan.bytes > 0 ? "≥ \(ByteFormat.string(scan.bytes))" : "—"
        default: return "—"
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
            Text(verbatim: DisplayText.escaped(target.name)).font(Theme.title(15))
            Text(verbatim: DisplayText.escaped(target.explanation)).font(Theme.body(12))
            if target.risk == .review {
                HStack(spacing: 6) {
                    SignalMark(size: 9)
                    Text("Review tier: opt in deliberately. Items go to the Trash by default.").font(Theme.body(11))
                }
            }
            if let paths = scan?.resolvedPaths, !paths.isEmpty {
                Rule()
                ForEach(paths, id: \.self) { Text(verbatim: DisplayText.escaped($0.path)).font(Theme.mono(10)).textSelection(.enabled) }
            }
            MonoLabel("id: \(target.id)", size: 9)
        }
        .padding(14)
        .frame(width: 380, alignment: .leading)
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
    }
}
