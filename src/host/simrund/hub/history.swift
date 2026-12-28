import Foundation

/// The ended runs, from the records that every SimRun there has been keeps in a folder of its own.
final class RunHistory {
  private nonisolated struct Stamp: Equatable, Sendable {
    var servers: [String]
    var changed: [String: Date]
  }

  private(set) var ended: [SRThing]?
  private(set) var folders: Set<String>
  var onChange: () -> Void = {}

  private var stamp: Stamp?
  private var checked = Date.distantPast
  private var isReading = false
  private var readAgain = false

  init() {
    var own = [CChar](repeating: 0, count: 1024)
    simrund_runs_dir(&own, own.count)
    folders = Set(UserDefaults.standard.stringArray(forKey: "RunFolders") ?? []).union([String(cString: &own)])
  }

  func update(_ groups: [SRThings]) {
    let new = Set(groups.compactMap { $0.runs }).subtracting(folders)
    if !new.isEmpty {
      folders.formUnion(new)
      UserDefaults.standard.set(Array(folders), forKey: "RunFolders")
      checked = .distantPast
    }
    guard -checked.timeIntervalSinceNow >= 0.8 else {
      return
    }
    guard !isReading else {
      readAgain = true
      return
    }
    isReading = true
    checked = .now
    let servers = groups.map { $0.identifier }
    Task(priority: .utility) {
      let (found, stamp) = await Self.read(folders, servers: servers, unless: stamp)
      isReading = false
      if let found {
        self.stamp = stamp
        ended = found
        onChange()
      }
      if readAgain {
        readAgain = false
        update(groups)
      }
    }
  }

  @concurrent private nonisolated static func read(_ folders: Set<String>, servers: [String], unless old: Stamp?) async -> sending ([SRThing]?, Stamp) {
    let changed = folders.compactMap { folder in modified(folder).map { (folder, $0) } }
    let stamp = Stamp(servers: servers, changed: Dictionary(uniqueKeysWithValues: changed))
    return (stamp == old ? nil : records(in: folders).map { SRThing.ended($0) }, stamp)
  }

  private nonisolated static func modified(_ path: String) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
  }

  /// The last 50 and every crash of a person's run, crashes first.
  private nonisolated static func records(in folders: Set<String>) -> [[String: Any]] {
    let look = SRLook.now()
    var runs: [String: [String: Any]] = [:]
    var latestStart: [String: Date] = [:]
    for folder in folders {
      for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".plist") {
        let path = folder + "/" + name.dropLast(6)
        guard var run = NSDictionary(contentsOfFile: path + ".plist") as? [String: Any], let launch = run["launchID"] as? String,
              launch + ".plist" == name, let started = run["started"] as? Date else {
          continue
        }
        if let log = run["log"] as? String {
          latestStart[log] = max(latestStart[log] ?? started, started)
        }
        if run["ended"] == nil {
          if let server = look.start(of: pid_t(run["server"] as? Int ?? 0)), server <= started {
            continue
          }
          run["crashed"] = false
          run["exit"] = ["reason": "Ended with its server"]
        }
        if FileManager.default.fileExists(atPath: path + ".jpeg") {
          run["picture"] = path + ".jpeg"
        }
        runs[launch] = run
      }
    }
    let dated = runs.values.map { run in
      var run = run
      let started = run["started"] as! Date, ended = run["ended"] as? Date, log = run["log"] as? String
      var isReused = log.map { latestStart[$0]! > started } ?? false
      let written = isReused ? nil : log.flatMap(modified)
      var last = ended ?? started
      if let written {
        if ended == nil {
          last = max(last, written)   // a server that disappeared recorded no end: it was later than this
        } else if written.timeIntervalSince(last) > 60 {
          isReused = true   // by a newer run whose record is gone
        }
      }
      if isReused {
        run["logReused"] = true
      }
      return (run: run, last: last, crashed: run["crashed"] as? Bool ?? false)
    }.sorted { $0.last > $1.last }
    let kept = dated.enumerated().filter { $0.offset < 50 || $0.element.crashed && $0.element.run["by"] as? String == "person" }.map(\.element)
    return (kept.filter(\.crashed) + kept.filter { !$0.crashed }).map(\.run)
  }
}
