import SwiftUI

struct BadgeCard: View {
    let title: String
    let subtitle: String
    let tint: Color

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.largeTitle)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(16)
    }
}

#Preview("Media Card") {
    BadgeCard(title: "Severance", subtitle: "S02E05 • Tomorrow", tint: .blue)
}

#Preview("Warning State") {
    BadgeCard(title: "Offline Mode", subtitle: "Using cached data", tint: .orange)
}
