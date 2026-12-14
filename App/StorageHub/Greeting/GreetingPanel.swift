import AppKit
import StorageHubCore
import SwiftUI

/// Non-activating floating panel near the menu bar. Never takes focus; auto-dismisses after 12 s
/// unless the pointer is over it. Only one is ever on screen.
@MainActor
final class GreetingPanelController {
    static let lifetime: Duration = .seconds(12)
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    private var hovering = false

    func show<Content: View>(appearance: AppearanceMode, @ViewBuilder content: () -> Content) {
        dismiss()
        let root = content()
            .environment(\.panelHover, { [weak self] inside in self?.setHovering(inside) })
            .frame(width: 340)
            .preferredColorScheme(appearance.colorScheme)
        let host = NSHostingView(rootView: root)
        let size = host.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.appearance = appearance.nsAppearance
        panel.contentView = host
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.maxX - size.width - 12, y: frame.maxY - size.height - 8))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        scheduleDismiss()
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel = nil
        hovering = false
    }

    private func setHovering(_ inside: Bool) {
        hovering = inside
        if inside { dismissTask?.cancel() } else { scheduleDismiss() }
    }

    private func scheduleDismiss() {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: Self.lifetime)
            guard !Task.isCancelled, let self, !self.hovering else { return }
            self.dismiss()
        }
    }
}

private struct PanelHoverKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (Bool) -> Void = { _ in }
}

extension EnvironmentValues {
    var panelHover: @MainActor @Sendable (Bool) -> Void {
        get { self[PanelHoverKey.self] }
        set { self[PanelHoverKey.self] = newValue }
    }
}

/// Shared frame for floating panels: plate, hairline outline, header strip.
struct PanelFrame<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content
    @Environment(\.panelHover) private var hover

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("storagehub").font(.system(size: 11, weight: .black).width(.expanded))
                Rule()
                MonoLabel(label, size: 9)
            }
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(Theme.sheet)
            .overlay(alignment: .bottom) { Rule() }
            content.padding(14)
        }
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
        .overlay(Rectangle().strokeBorder(Theme.rule, lineWidth: Theme.hairline))
        .onHover { hover($0) }
    }
}

struct GreetingView: View {
    let content: GreetingContent
    let onReview: () -> Void
    let onDismiss: () -> Void
    let onDisable: () -> Void

    var body: some View {
        PanelFrame(label: Date().formatted(.dateTime.weekday(.wide).day().month(.abbreviated))) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    SignalMark(size: 11)
                    Text(verbatim: content.salutation).font(Theme.title(18))
                }
                ForEach(Array(content.lines.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line).font(Theme.mono(12)).fixedSize(horizontal: false, vertical: true)
                }
                if content.lines.isEmpty {
                    Aside(text: "nothing new since yesterday")
                }
                HStack(spacing: 8) {
                    if content.hasSafeReclaimable {
                        // Opens the usual preview. Never cleans from here.
                        Button("Review & clean", action: onReview).buttonStyle(.sheet(.primary))
                    }
                    Button("Not now", action: onDismiss).buttonStyle(.sheet(.secondary))
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Don't greet me", action: onDisable).buttonStyle(.sheet(.quiet))
                }
                .padding(.top, 4)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("StorageHub greeting")
    }
}

struct ReportReadyView: View {
    let headline: String
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        PanelFrame(label: "weekly report") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    SignalMark(size: 11)
                    Text("Weekly report").font(Theme.title(18))
                }
                Text(verbatim: headline).font(Theme.mono(12))
                HStack(spacing: 8) {
                    Button("Open report", action: onOpen).buttonStyle(.sheet(.primary))
                    Button("Later", action: onDismiss).buttonStyle(.sheet(.secondary))
                }
            }
        }
    }
}
