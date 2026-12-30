import SwiftUI
import AppIntents

// ---- 1. Real macOS AppIntent (callable by Spotlight / Shortcuts — and now by SimRun CLI in-process!) ----
struct AddMovieIntent: AppIntent {
    static var title: LocalizedStringResource = "Add Movie to Library"
    static var description = IntentDescription("Adds a movie title to the local library.")

    @Parameter(title: "Movie Title")
    var movieTitle: String

    init() {
        self.movieTitle = ""
    }

    init(movieTitle: String) {
        self.movieTitle = movieTitle
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let added = "Added '\(movieTitle)' (id=42)"
        LibraryHub.shared.lastIntentOutput = added
        return .result(value: added)
    }
}

@MainActor
final class LibraryHub: ObservableObject {
    static let shared = LibraryHub()
    @Published var lastIntentOutput = "None"
    @Published var lastSavedDoc = "None"
    @Published var reopenedCount = 0
}

// Bridge exposed for our prototype CLI runner to verify AppIntent execution + discovery cleanly
@_cdecl("simrun_list_and_run_intent")
@MainActor
public func simrun_list_and_run_intent(_ titleCStr: UnsafePointer<CChar>, _ cb: @escaping @convention(c) (UnsafePointer<CChar>) -> Void) {
    let movie = String(cString: titleCStr)
    Task { @MainActor in
        let intent = AddMovieIntent(movieTitle: movie)
        let res = try? await intent.perform()
        let out = "Intent=\(AddMovieIntent.title) | result=\(res?.value ?? "nil") | hub=\(LibraryHub.shared.lastIntentOutput)"
        out.withCString { cb($0) }
    }
}

// ---- 2. Multi-Window @FocusedValue Routing + Close-Last-Window Reopen ----
struct ActiveDocKey: FocusedValueKey {
    typealias Value = String
}
extension FocusedValues {
    var activeDocID: String? {
        get { self[ActiveDocKey.self] }
        set { self[ActiveDocKey.self] = newValue }
    }
}

final class MultiWinDelegate: NSObject, NSApplicationDelegate {
    var openWindowAction: OpenWindowAction?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        LibraryHub.shared.reopenedCount += 1
        if !flag {
            openWindowAction?(id: "doc", value: "Reopened-Doc")
        }
        return true
    }
}

struct DocWindowView: View {
    let docID: String
    @ObservedObject var hub = LibraryHub.shared
    @Environment(\.openWindow) private var openWindow
    let delegate: MultiWinDelegate

    var body: some View {
        VStack(spacing: 12) {
            Text("Window: \(docID)").font(.title3.bold()).accessibilityIdentifier("docTitle")
            Text("Last Saved: \(hub.lastSavedDoc)").accessibilityIdentifier("lastSaved")
            Text("Last Intent: \(hub.lastIntentOutput)").accessibilityIdentifier("lastIntent")
            Text("Reopens: \(hub.reopenedCount)").accessibilityIdentifier("reopenCount")
            Button("Open Second Window") {
                openWindow(id: "doc", value: "Doc-B")
            }
            .accessibilityIdentifier("openSecondBtn")
        }
        .padding(24)
        .frame(width: 360, height: 200)
        .focusedSceneValue(\.activeDocID, docID)
        .onAppear { delegate.openWindowAction = openWindow }
    }
}

struct DocCommands: Commands {
    @FocusedValue(\.activeDocID) private var activeDocID

    var body: some Commands {
        CommandMenu("Document") {
            Button("Save Focused Document") {
                LibraryHub.shared.lastSavedDoc = activeDocID ?? "NO_FOCUSED_DOC"
            }
            .keyboardShortcut("s", modifiers: .command)
        }
    }
}

@main
struct MultiWinIntentsApp: App {
    @NSApplicationDelegateAdaptor(MultiWinDelegate.self) var delegate

    var body: some Scene {
        WindowGroup(id: "doc", for: String.self) { $docID in
            DocWindowView(docID: docID ?? "Doc-A", delegate: delegate)
        } defaultValue: {
            "Doc-A"
        }
        .commands {
            DocCommands()
        }
    }
}
