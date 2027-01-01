// Data of every kind, and a database that is written to all the time, as SwiftData and Core Data have them (tests/checks/mac-state.sh).
import Foundation
import SQLite3

@objc(Store) @MainActor final class Store: NSObject {
  private static let files = [URL.documentsDirectory, FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.example.skyroom.mactest")!].map { $0.appending(path: "note") }
  private static let password = ["class": "genp", "svce": "note"]
  @objc static func keep(_ note: String) {
    Probe.set(note, for: "note")
    for file in files {
      try! note.write(to: file, atomically: true, encoding: .utf8)
    }
    _ = Keychain.delete(password)
    _ = Keychain.add(password.merging(["v_Data": note]) { $1 })
  }
  @objc static func kept() -> String {
    let all = [UserDefaults.standard, UserDefaults(suiteName: "com.example.skyroom.mactest.suite")!].map { $0.string(forKey: "note") ?? "none" }
    return (all + files.map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "none" } + [Keychain.find(password)]).joined(separator: ",")
  }

  // A program of the app's that writes two files in turn, each time the same into both.
  @objc static func startHelper() {
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/bin/sh")
    helper.arguments = ["-c", "cd \"$0\"; while let n+=1 && kill -0 $PPID 2> /dev/null; do echo $n >> Documents/first; echo $n >> tmp/last; done", NSHomeDirectory()]
    try! helper.run()
  }

  static var database: OpaquePointer?
  private static func open() {
    guard database == nil else { return }
    let file = URL.applicationSupportDirectory.appending(path: "store.sqlite").path
    precondition(sqlite3_open(file, &database) == SQLITE_OK && run("PRAGMA journal_mode=WAL") == "wal")
    _ = run("CREATE TABLE IF NOT EXISTS one(text); CREATE TABLE IF NOT EXISTS other(text)")
  }
  private static func run(_ sql: String) -> String {
    var answer = ""
    let status = sqlite3_exec(database, sql, { answer, count, values, _ in
      answer!.assumingMemoryBound(to: String.self).pointee += (0..<Int(count)).map { values![$0].map { String(cString: $0) } ?? "nil" }.joined(separator: ",")
      return 0
    }, &answer, nil)
    return status == SQLITE_OK ? answer : String(cString: sqlite3_errmsg(database))
  }

  // Each transaction adds to both tables, and a checkpoint moves them into the main file now and then.
  @objc static func fill() {
    open()
    Timer.scheduledTimer(withTimeInterval: 0.001, repeats: true) { _ in
      MainActor.assumeIsolated {
        _ = run("BEGIN; INSERT INTO one VALUES(hex(randomblob(2000))); INSERT INTO other VALUES(hex(randomblob(2000))); COMMIT")
      }
    }
  }
  @objc static func holds() -> String {
    open()
    return run("SELECT (SELECT count(*) FROM one), (SELECT count(*) FROM other)") + "," + run("PRAGMA integrity_check")
  }
}
