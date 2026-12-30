import SwiftUI

struct EnvAuditContentView: View {
    @State private var text = "Hello cursor"
    @State private var deleteClicks = 0
    @State private var hoveredLink = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Price: \((1234.56).formatted(.number.precision(.fractionLength(2))))")
                    .font(.headline)
                    .accessibilityIdentifier("priceLabel")
                Spacer()
                Text("Open Docs")
                    .foregroundStyle(.blue)
                    .underline()
                    .onHover { inside in
                        hoveredLink = inside
                        if inside {
                            NSCursor.pointingHand.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                    .accessibilityIdentifier("docsLink")
            }

            TextField("Type here", text: $text)
                .accessibilityIdentifier("cursorTextField")

            // ScrollView whose content width shrinks under Legacy Always-Visible Scrollbars!
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(0..<15, id: \.self) { i in
                        Text("Row \(i): macOS scrollbar layout stress item")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("row_\(i)")
                    }
                }
                .padding(8)
            }
            .frame(height: 90)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))

            // Transparent overlay stealing clicks from Delete button ("Who Ate My Event?" test!)
            ZStack {
                Button("Delete Item (\(deleteClicks))") {
                    deleteClicks += 1
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .accessibilityIdentifier("deleteBtn")

                // Buggy invisible overlay sitting right on top of Delete!
                Color.white.opacity(0.001)
                    .onTapGesture {
                        // silently swallows clicks!
                    }
                    .accessibilityIdentifier("sneakyOverlay")
            }
            .frame(height: 36)
        }
        .padding(20)
        .frame(width: 440, height: 280)
    }
}

@main
struct EnvAuditApp: App {
    var body: some Scene {
        WindowGroup {
            EnvAuditContentView()
        }
        .commands {
            CommandMenu("Actions") {
                Button("Quick Find") {}
                    .keyboardShortcut("k", modifiers: .command)
                Button("Quick Filter (Collision!)") {}
                    .keyboardShortcut("k", modifiers: .command)
                Button("Disabled Export") {}
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(true)
            }
        }
    }
}
