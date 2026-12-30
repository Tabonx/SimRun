import SwiftUI

@main
struct AuditApp: App {
    var body: some Scene {
        WindowGroup("AuditApp") {
            ZStack(alignment: .bottomTrailing) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("The Lord of the Rings: The Return of the King — Extended Edition")
                        .lineLimit(1)
                        .font(.title2.bold())
                        .accessibilityIdentifier("longMovieTitle")

                    HStack {
                        Button("Healthy Button") {}
                            .accessibilityIdentifier("healthyBtn")
                        Spacer()
                        Button("Covered Button") {}
                            .accessibilityIdentifier("coveredBtn")
                    }
                    Spacer()
                }
                .padding(20)

                // Deliberate occluding overlay covering bottom-right area at narrow heights or over coveredBtn!
                Color.red.opacity(0.6)
                    .frame(width: 160, height: 120)
                    .offset(y: -110)
                    .allowsHitTesting(true)
            }
            .frame(minWidth: 260, minHeight: 220)
        }
    }
}
