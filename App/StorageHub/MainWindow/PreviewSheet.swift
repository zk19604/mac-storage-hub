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
                Text(model.settings.dryRun ? "Preview (dry run)" : "Review before cleaning").font(.title2.bold())
                Text("\(plan.runnableItems.count) actions · about \(ByteFormat.string(plan.estimatedBytes)). Nothing changes until you confirm.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            Divider()
            if plan.items.isEmpty {
                ContentUnavailableView("Nothing to clean", systemImage: "checkmark.circle")
            } else {
                List {
                    ForEach([RiskTier.safe, .review], id: \.self) { tier in
                        let items = plan.items.filter { $0.risk == tier }
                        if !items.isEmpty {
                            Section {
                                ForEach(items) { PlanRow(item: $0) }
                            } header: {
                                HStack { RiskBadge(risk: tier); Text(tier == .safe ? "Regenerable caches" : "Review carefully") }
                            }
                        }
                    }
                }
            }
            Divider()
            footer(plan)
        }
    }

    private func footer(_ plan: CleanPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if plan.duplicatesRemoved > 0 {
                Text("\(plan.duplicatesRemoved) overlapping item(s) were merged so nothing is counted twice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if plan.usesTrash && !model.settings.dryRun {
                Label("Items moved to the Trash only free space once you empty the Trash.", systemImage: "trash")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if plan.usesPermanentDelete && !model.settings.dryRun {
                Toggle("I understand permanently deleted items can't be recovered", isOn: $confirmedPermanent)
            }
            HStack {
                // Cancel is the escape/default-dismiss action; the destructive button is never the default.
                Button("Cancel") { model.dismissSheet() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview only") { model.execute(dryRun: true) }
                    .disabled(plan.isEmpty)
                Button(primaryLabel(plan), role: model.settings.dryRun ? nil : .destructive) {
                    model.execute(dryRun: model.settings.dryRun)
                }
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
            ProgressView(value: Double(model.liveResults.count), total: Double(max(1, plan.items.count)))
                .frame(width: 360)
            Text(model.currentItemName.map { "Cleaning \($0)…" } ?? "Finishing…")
            Text("\(model.liveResults.count) of \(plan.items.count) done").font(.callout).foregroundStyle(.secondary)
            Button("Stop") { model.cancelCleaning() }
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
                Text(ByteFormat.string(item.estimatedBytes)).monospacedDigit()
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
                    .foregroundStyle(item.method == .permanent ? Color.red : Color.secondary)
                if case .command(_, let fallback) = item.action, !fallback.isEmpty {
                    Text("· falls back to \(item.fallbackMethod.label.lowercased()) if the tool isn't installed")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let refusal = item.refusal {
                Label("Blocked: \(DisplayText.escaped(refusal))", systemImage: "hand.raised.fill").font(.caption).foregroundStyle(.red)
            }
            ForEach(item.warnings, id: \.self) {
                Label(DisplayText.escaped($0), systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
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
                Text(report.dryRun ? "Dry run complete. Nothing was changed." : "Cleanup finished").font(.title2.bold())
                if !report.dryRun {
                    Text("Reclaimed \(ByteFormat.string(report.reclaimedBytes))").font(.headline)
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
                            Button("Empty Trash…") { model.prepareEmptyTrash() }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            Divider()
            List(report.results) { result in
                HStack(alignment: .top) {
                    Image(systemName: symbol(result.outcome)).foregroundStyle(color(result.outcome))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(DisplayText.escaped(result.name))
                        Text(DisplayText.escaped(describe(result.outcome))).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(ByteFormat.string(report.dryRun ? result.bytesEstimated : result.bytesReclaimed)).monospacedDigit()
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { model.dismissSheet() }.keyboardShortcut(.defaultAction)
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
        case .succeeded: .green
        case .dryRun, .skipped: .secondary
        case .partial: .orange
        case .failed, .refused: .red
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
