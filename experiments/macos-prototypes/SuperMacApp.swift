import SwiftUI
import UniformTypeIdentifiers

struct CounterBadge: View {
    let count: Int
    var body: some View {
        Text("Count: \(count)")
            .font(.title3.monospacedDigit())
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityIdentifier("counterBadge")
    }
}

@main
struct SuperMacApp: App {
    @State private var count = 0
    @State private var droppedText = "Nothing dropped yet"

    var body: some Scene {
        WindowGroup("SuperMacApp") {
            VStack(alignment: .leading, spacing: 14) {
                Text(NSLocalizedString("welcome_title", comment: ""))
                    .font(.title.bold())
                    .accessibilityIdentifier("welcomeTitle")

                Text(NSLocalizedString("welcome_subtitle", comment: ""))
                    .foregroundStyle(.secondary)

                HStack {
                    Button(NSLocalizedString("bump_button", comment: "")) {
                        count += 1
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("bumpBtn")

                    CounterBadge(count: count)
                }

                VStack {
                    Text("Drop Zone: \(droppedText)")
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6])))
                        .accessibilityIdentifier("dropZone")
                }
                .onDrop(of: [.plainText, .fileURL], isTargeted: nil) { providers in
                    for p in providers {
                        _ = p.loadObject(ofClass: String.self) { str, _ in
                            if let str {
                                DispatchQueue.main.async { droppedText = "Dropped: \(str)" }
                            }
                        }
                    }
                    return true
                }
            }
            .padding(24)
            .frame(width: 480, height: 260)
        }
    }
}
