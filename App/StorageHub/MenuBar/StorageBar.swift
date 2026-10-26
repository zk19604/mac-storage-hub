import SwiftUI

struct StorageBar: View {
    let usedFraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(usedFraction > 0.9 ? Color.red : usedFraction > 0.75 ? Color.orange : Color.accentColor)
                    .frame(width: proxy.size.width * usedFraction)
            }
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel("Disk usage")
        .accessibilityValue("\(Int(usedFraction * 100)) percent used")
    }
}
