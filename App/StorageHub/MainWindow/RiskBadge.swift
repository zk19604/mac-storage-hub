import StorageHubCore
import SwiftUI

/// Risk by glyph and word, never colour (DESIGN.md "Risk marks").
struct RiskBadge: View {
    let risk: RiskTier

    private var glyph: String {
        switch risk {
        case .safe: "○"
        case .review: "◐"
        case .manual: "●"
        }
    }

    private var label: String {
        switch risk {
        case .safe: "safe"
        case .review: "review"
        case .manual: "manual only"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(glyph).font(.system(size: 10))
            MonoLabel(label, size: 9, color: risk == .safe ? Theme.graphite : Theme.ink)
            if risk == .manual { Image(systemName: "lock").font(.system(size: 8, weight: .light)) }
        }
        .foregroundStyle(Theme.ink)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Risk: \(label)")
    }
}

struct StaleBadge: View {
    var body: some View {
        MonoLabel("stale", size: 9, color: Theme.ink)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .overlay(Rectangle().strokeBorder(Theme.ink, style: StrokeStyle(lineWidth: Theme.hairline, dash: [2, 2])))
    }
}
