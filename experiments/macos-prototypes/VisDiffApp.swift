import SwiftUI

struct HeaderBarView: View {
    var body: some View {
        HStack {
            Text("Media Library")
                .font(.title2.bold())
                .accessibilityIdentifier("headerTitle")
            Spacer()
        }
    }
}

struct PrimaryActionCard: View {
    let regressed: Bool
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Dune: Part Two")
                    .font(.headline)
                    .accessibilityIdentifier("movieTitle")
                Text("Sci-Fi • 2024 • 166 min")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(regressed ? "Watch Now (Very Long Clipped Label)" : "Watch Now") {}
                .buttonStyle(.borderedProminent)
                .tint(regressed ? .red : .blue)
                .frame(width: regressed ? 110 : 120)
                .offset(x: regressed ? -18 : 0, y: regressed ? 6 : 0)
                .accessibilityIdentifier("watchNowBtn")
        }
        .padding(16)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct FooterStatusView: View {
    var body: some View {
        HStack {
            Text("Synced 2m ago").font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
    }
}

@main
struct VisDiffApp: App {
    let regressed = ProcessInfo.processInfo.environment["SIMRUN_REGRESSED"] == "1"

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 20) {
                HeaderBarView()
                PrimaryActionCard(regressed: regressed)
                Spacer()
                FooterStatusView()
            }
            .padding(24)
            .frame(width: 520, height: 240)
        }
    }
}
