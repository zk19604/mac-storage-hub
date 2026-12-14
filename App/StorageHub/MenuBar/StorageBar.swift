import SwiftUI

/// Kept for call sites; the sheet's capacity rail.
struct StorageBar: View {
    let usedFraction: Double
    var body: some View { CapacityRail(usedFraction: usedFraction, height: 8) }
}
