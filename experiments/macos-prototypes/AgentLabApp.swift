import SwiftUI

final class LabStore: ObservableObject {
    @Published var searchResult = "Idle"
    @Published var documentText = "Hello"
    @Published var triggerBadStateUpdate = false
    @Published var badCounter = 0

    // Classic async race bug: two requests fired in order ("d" then "dune") without cancelling or guarding stale responses!
    func runSearchRace() {
        let queries = ["d", "dune"]
        for q in queries {
            let url = URL(string: "https://api.simrun.test/search?q=\(q)")!
            URLSession.shared.dataTask(with: url) { data, _, _ in
                if let data, let s = String(data: data, encoding: .utf8) {
                    DispatchQueue.main.async {
                        self.searchResult = s
                    }
                }
            }.resume()
        }
    }

    func appendWord(_ word: String, undoManager: UndoManager?) {
        let prev = documentText
        documentText = prev + " " + word
        undoManager?.registerUndo(withTarget: self) { target in
            let current = target.documentText
            target.documentText = prev
            undoManager?.registerUndo(withTarget: target) { t2 in
                t2.documentText = current
            }
        }
    }

    // Deliberately unexecuted branch to verify Coverage Diff Proof catches dead/untested lines!
    func untestedEmergencyFallback() -> String {
        let a = "never"
        let b = "called"
        return "\(a)-\(b)"
    }
}

struct BadRuntimeIssueSubView: View {
    @ObservedObject var store: LabStore
    var body: some View {
        // Deliberately mutates @Published during view update to trigger REAL SwiftUI runtime issue!
        if store.triggerBadStateUpdate && store.badCounter == 0 {
            store.badCounter += 1
        }
        return Text("BadCounter: \(store.badCounter)")
            .accessibilityIdentifier("badCounterText")
    }
}

@main
struct AgentLabApp: App {
    @StateObject private var store = LabStore()
    @Environment(\.undoManager) private var envUndo

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 12) {
                Text("Search: \(store.searchResult)").accessibilityIdentifier("searchResult")
                Text("Doc: \(store.documentText)").accessibilityIdentifier("docText")
                BadRuntimeIssueSubView(store: store)
                HStack(spacing: 8) {
                    Button("Run Search Race") { store.runSearchRace() }
                        .accessibilityIdentifier("raceBtn")
                    Button("Edit Doc") {
                        let um = NSApp.windows.first?.undoManager ?? envUndo
                        store.appendWord("World", undoManager: um)
                    }
                    .accessibilityIdentifier("editDocBtn")
                    Button("Trigger Runtime Issue") { store.triggerBadStateUpdate = true }
                        .accessibilityIdentifier("issueBtn")
                    Button("Export PDF") {
                        // Dead button bug: handler does NOTHING!
                    }
                    .accessibilityIdentifier("deadExportBtn")
                }
            }
            .padding(24)
            .frame(width: 540, height: 220)
        }
    }
}
