import SwiftUI
import SQLite3

final class PerfModel: ObservableObject {
    @Published var mode = "idle"
    @Published var tickCount = 0
    @Published var sqlRowsRead = 0
    var leakyTimer: Timer?
    var db: OpaquePointer?

    init() {
        sqlite3_open(":memory:", &db)
        sqlite3_exec(db, "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT);", nil, nil, nil)
        for i in 0..<120 {
            sqlite3_exec(db, "INSERT INTO items VALUES (\(i), 'Item \(i)');", nil, nil, nil)
        }
    }

    func startLeakyTimer() {
        leakyTimer?.invalidate()
        leakyTimer = Timer.scheduledTimer(withTimeInterval: 0.015, repeats: true) { [weak self] _ in
            self?.tickCount += 1
        }
    }

    func stopLeakyTimer() {
        leakyTimer?.invalidate()
        leakyTimer = nil
    }

    @inline(never)
    func runNPlusOneOnMainThread() {
        var count = 0
        for i in 0..<100 {
            var stmt: OpaquePointer?
            let sql = "SELECT name FROM items WHERE id = \(i);"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW {
                    count += 1
                }
                sqlite3_finalize(stmt)
            }
        }
        sqlRowsRead = count
    }
}

@main
struct PerfAuditApp: App {
    @StateObject private var model = PerfModel()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Button("Start Leaky 60Hz Timer") { model.startLeakyTimer() }
                        .accessibilityIdentifier("startTimerBtn")
                    Button("Stop Timer") { model.stopLeakyTimer() }
                        .accessibilityIdentifier("stopTimerBtn")
                    Button("Show Lazy List") { model.mode = "lazy" }
                        .accessibilityIdentifier("lazyBtn")
                    Button("Show Non-Lazy VStack") { model.mode = "eager" }
                        .accessibilityIdentifier("eagerBtn")
                    Button("Run N+1 SQL") { model.runNPlusOneOnMainThread() }
                        .accessibilityIdentifier("sqlBtn")
                }
                Text("Ticks: \(model.tickCount) | SQL: \(model.sqlRowsRead) | Mode: \(model.mode)")
                    .accessibilityIdentifier("perfStatus")

                if model.mode == "lazy" {
                    List(0..<800, id: \.self) { i in
                        HStack {
                            Image(systemName: "film")
                            Text("Lazy Row #\(i)")
                        }
                    }
                } else if model.mode == "eager" {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(0..<800, id: \.self) { i in
                                HStack {
                                    Text("Eager Row #\(i)")
                                    TextField("", text: .constant("val \(i)")).frame(width: 80)
                                }
                            }
                        }
                    }
                } else {
                    Spacer()
                }
            }
            .padding(16)
            .frame(width: 680, height: 360)
        }
    }
}
