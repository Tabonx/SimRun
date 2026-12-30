import SwiftUI
import SQLite3

final class LocalDB {
    var db: OpaquePointer?
    let dir: URL
    let dbURL: URL

    init() {
        let base = ProcessInfo.processInfo.environment["SIMRUN_DATA_DIR"] ?? NSTemporaryDirectory() + "simrun-statediff"
        self.dir = URL(fileURLWithPath: base)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.dbURL = dir.appendingPathComponent("library.sqlite")
        sqlite3_open(dbURL.path, &db)
        exec("CREATE TABLE IF NOT EXISTS movies (id INTEGER PRIMARY KEY, title TEXT, rating INTEGER, watched INTEGER);")
        exec("DELETE FROM movies;")
        exec("INSERT INTO movies VALUES (1, 'Dune', 8, 0);")
        exec("INSERT INTO movies VALUES (2, 'TempDraft', 5, 0);")
        try? "{\"draft\":\"initial\"}".write(to: dir.appendingPathComponent("draft.json"), atomically: true, encoding: .utf8)
        UserDefaults.standard.set(false, forKey: "sr_compactMode")
        UserDefaults.standard.set(0, forKey: "sr_editsCount")
        UserDefaults.standard.removeObject(forKey: "sr_lastSelectedMovie")
        UserDefaults.standard.synchronize()
    }

    func exec(_ sql: String) {
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    func applyUserEdit() {
        // Mutates UserDefaults + Files + SQLite rows all from one UI action!
        UserDefaults.standard.set(true, forKey: "sr_compactMode")
        UserDefaults.standard.set(1, forKey: "sr_editsCount")
        UserDefaults.standard.set("Arrival", forKey: "sr_lastSelectedMovie")
        UserDefaults.standard.synchronize()

        try? "{\"draft\":\"updated\",\"movie\":\"Arrival\",\"rating\":9}".write(to: dir.appendingPathComponent("draft.json"), atomically: true, encoding: .utf8)
        let notesDir = dir.appendingPathComponent("notes")
        try? FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        try? "Great sci-fi film about language and time.".write(to: notesDir.appendingPathComponent("arrival.md"), atomically: true, encoding: .utf8)

        exec("UPDATE movies SET rating = 10, watched = 1 WHERE id = 1;")
        exec("DELETE FROM movies WHERE id = 2;")
        exec("INSERT INTO movies VALUES (3, 'Arrival', 9, 1);")
    }
}

@main
struct StateDiffApp: App {
    let store = LocalDB()
    @State private var status = "Initial"

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 16) {
                Text("State & Persistence Diff Demo").font(.title2.bold())
                Text("Status: \(status)").accessibilityIdentifier("statusText")
                Button("Save Review & Sync DB") {
                    store.applyUserEdit()
                    status = "Saved!"
                }
                .accessibilityIdentifier("saveActionBtn")
            }
            .padding(32)
            .frame(width: 420, height: 220)
        }
    }
}
