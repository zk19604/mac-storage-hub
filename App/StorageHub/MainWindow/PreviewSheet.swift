import StorageHubCore
import SwiftUI

struct PreviewSheet: View {
    @Environment(AppModel.self) private var model
    @State private var confirmedPermanent = false

    var body: some View {
        VStack(spacing: 0) {
            if let report = model.report {
                ResultsView(report: report)
            } else if let plan = model.plan {
                if model.isCleaning { progress(plan) } else { preview(plan) }
            }
        }
        .frame(width: 720, height: 560)
        .onChange(of: model.plan?.id) { confirmedPermanent = false }
    }

    // MARK: Preview

    private func preview(_ plan: CleanPlan) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    SignalMark(size: 12)
                    MonoLabel(model.settings.dryRun ? "preview / dry run" : "preview / confirm", size: 10, color: Theme.ink)
                }
                Text(model.settings.dryRun ? "Dry run" : "Review before cleaning").font(Theme.title(22))
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    DisplayFigure(value: ByteFormat.string(plan.estimatedBytes), size: 34)
                    Aside(text: "\(plan.runnableItems.count) actions · nothing changes until you confirm")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            Rule()
            if plan.items.isEmpty {
                SheetEmptyState(title: "Nothing to clean", detail: "every selected item is already empty or gone; rescan to update the list").padding(16)
                Spacer()
            } else {
                List {
                    ForEach([RiskTier.safe, .review], id: \.self) { tier in
                        let items = plan.items.filter { $0.risk == tier }
                        if !items.isEmpty {
                            Section {
                                ForEach(items) { PlanRow(item: $0) }
                            } header: {
                                HStack { RiskBadge(risk: tier); MonoLabel(tier == .safe ? "regenerable caches" : "review carefully", size: 9) }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            Rule()
            footer(plan)
        }
    }

    private func footer(_ plan: CleanPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if plan.duplicatesRemoved > 0 {
                Text("\(plan.duplicatesRemoved) overlapping item(s) were merged so nothing is counted twice.")
                    .font(Theme.body(11)).foregroundStyle(Theme.graphite)
            }
            if plan.usesTrash && !model.settings.dryRun {
                Aside(text: "items moved to the Trash only free space once you empty the Trash")
            }
            if plan.usesPermanentDelete && !model.settings.dryRun {
                HStack(spacing: 8) {
                    SheetCheckbox(isOn: $confirmedPermanent, label: "I understand permanently deleted items can't be recovered")
                    Text("I understand permanently deleted items can't be recovered").font(Theme.body(12))
                }
            }
            HStack {
                // Cancel is the escape/default-dismiss action; the destructive button is never the default.
                Button("Cancel") { model.dismissSheet() }
                    .buttonStyle(.sheetSecondary)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview only") { model.execute(dryRun: true) }
                    .buttonStyle(.sheetQuiet)
                    .disabled(plan.isEmpty)
                // The only solid red control in the app: the destructive confirm.
                Button(primaryLabel(plan), role: model.settings.dryRun ? nil : .destructive) {
                    model.execute(dryRun: model.settings.dryRun)
                }
                .buttonStyle(model.settings.dryRun ? .sheetPrimary : .sheetDestructive)
                .disabled(plan.isEmpty || (plan.usesPermanentDelete && !model.settings.dryRun && !confirmedPermanent))
            }
        }
        .padding(16)
    }

    private func primaryLabel(_ plan: CleanPlan) -> String {
        if model.settings.dryRun { return "Run dry run" }
        return "\(plan.usesPermanentDelete ? "Delete" : "Move to Trash") \(plan.runnableItems.count) items · \(ByteFormat.string(plan.estimatedBytes))"
    }

    // MARK: Progress

    private func progress(_ plan: CleanPlan) -> some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressLine(fraction: Double(model.liveResults.count) / Double(max(1, plan.items.count)))
                .frame(width: 360)
            Text(verbatim: model.currentItemName.map { "Cleaning \(DisplayText.escaped($0))…" } ?? "Finishing…").font(Theme.body(13))
            MonoLabel("\(model.liveResults.count) of \(plan.items.count) done", size: 10)
            Button("Stop") { model.cancelCleaning() }.buttonStyle(.sheetSecondary)
            Spacer()
        }
    }
}

private struct PlanRow: View {
    let item: CleanPlanItem

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(DisplayText.escaped(item.name))
                Spacer()
                Text(ByteFormat.string(item.estimatedBytes)).font(Theme.mono(12))
            }
            if case .removeContents(let root, _) = item.action, !item.previewedChildren.isEmpty {
                Text(DisplayText.escaped(root.path)).font(.caption.monospaced()).textSelection(.enabled)
                ForEach(item.previewedChildren, id: \.self) { child in
                    Text(DisplayText.escaped(child.path)).font(.caption.monospaced()).textSelection(.enabled)
                }
            } else {
                Text(DisplayText.escaped(item.displayDescription))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack(spacing: 6) {
                Text(item.method.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(item.method == .permanent ? Theme.signal : Theme.graphite)
                if case .command(_, let fallback) = item.action, !fallback.isEmpty {
                    Text("· falls back to \(item.fallbackMethod.label.lowercased()) if the tool isn't installed")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let refusal = item.refusal {
                Label("Blocked: \(DisplayText.escaped(refusal))", systemImage: "hand.raised.fill").font(.caption).foregroundStyle(Theme.signal)
            }
            ForEach(item.warnings, id: \.self) {
                Label(DisplayText.escaped($0), systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.ink)
            }
        }
        .padding(.vertical, 2)
        .opacity(item.isRunnable ? 1 : 0.6)
    }
}

private struct ResultsView: View {
    @Environment(AppModel.self) private var model
    let report: CleanReport

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if let error = report.loggingError {
                    Label(error, systemImage: "exclamationmark.triangle")
                }
                MonoLabel(report.dryRun ? "dry run / complete" : "cleanup / finished", size: 10, color: Theme.ink)
                Text(report.dryRun ? "Nothing was changed." : "Cleanup finished").font(Theme.title(22))
                if !report.dryRun {
                    DisplayFigure(value: ByteFormat.string(report.reclaimedBytes), caption: "reclaimed", size: 34)
                    if let delta = report.freeSpaceDelta {
                        Text("Free space changed by \(delta >= 0 ? "+" : "-")\(ByteFormat.string(abs(delta))) (measured)")
                            .foregroundStyle(.secondary)
                    }
                    if report.bytesAwaitingTrashEmpty > 0 {
                        HStack {
                            Label("\(ByteFormat.string(report.bytesAwaitingTrashEmpty)) is in the Trash. Space is only freed after you empty it.",
                                  systemImage: "trash")
                                .font(.callout)
                            Spacer()
                            // Without Full Disk Access the app can't read ~/.Trash, so it can't preview emptying it.
                            if !model.trashNeedsAccess {
                                Button("Empty Trash…") { model.prepareEmptyTrash() }.buttonStyle(.sheetSecondary)
                            } else {
                                Button("Grant access to empty it") { model.openFullDiskAccessSettings() }.buttonStyle(.sheetSecondary)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            Rule()
            List(report.results) { result in
                HStack(alignment: .top) {
                    Image(systemName: symbol(result.outcome)).foregroundStyle(color(result.outcome))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(DisplayText.escaped(result.name))
                        Text(DisplayText.escaped(describe(result.outcome))).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(ByteFormat.string(report.dryRun ? result.bytesEstimated : result.bytesReclaimed)).font(Theme.mono(12))
                }
            }
            .scrollContentBackground(.hidden)
            Rule()
            HStack {
                Spacer()
                Button("Done") { model.dismissSheet() }.buttonStyle(.sheetPrimary).keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }

    private func symbol(_ o: ItemOutcome) -> String {
        switch o {
        case .succeeded: "checkmark.circle.fill"
        case .dryRun: "eye.circle"
        case .partial, .failed: "exclamationmark.triangle.fill"
        case .skipped: "arrow.uturn.right.circle"
        case .refused: "hand.raised.fill"
        }
    }

    private func color(_ o: ItemOutcome) -> Color {
        switch o {
        case .succeeded: Theme.ink
        case .dryRun, .skipped: Theme.graphite
        case .partial: Theme.ink
        case .failed, .refused: Theme.signal
        }
    }

    private func describe(_ o: ItemOutcome) -> String {
        switch o {
        case .succeeded: "Done"
        case .dryRun: "Would run (dry run)"
        case .partial(let why): "Partly done. \(why)"
        case .failed(let why): "Failed. \(why)"
        case .skipped(let why): "Skipped. \(why)"
        case .refused(let why): "Blocked. \(why)"
        }
    }
}
