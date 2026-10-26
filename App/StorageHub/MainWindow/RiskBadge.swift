import SwiftUI
import StorageHubCore

struct RiskBadge: View {
    let risk: RiskTier

    private var color: Color {
        switch risk {
        case .safe: .green
        case .review: .orange
        case .manual: .gray
        }
    }

    private var label: String {
        switch risk {
        case .safe: "Safe"
        case .review: "Review"
        case .manual: "Manual"
        }
    }

    var body: some View {
        // Text label as well as colour, so the tier isn't conveyed by colour alone.
        Text(label)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color == .gray ? Color.secondary : color)
    }
}

struct StaleBadge: View {
    var body: some View {
        Text("Stale")
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.18), in: Capsule())
            .foregroundStyle(.orange)
    }
}
