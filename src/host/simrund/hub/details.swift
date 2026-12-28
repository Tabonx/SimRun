import SwiftUI

struct RunStatus: Equatable {
  var text: String
  var symbol: String?   // nil while it is busy
  var tint: Color
}

extension SRThing {
  var status: RunStatus {
    var symbol: NSString?, tint = NSColor.secondaryLabelColor
    let text = status(withSymbol: &symbol, tint: &tint)
    return RunStatus(text: text, symbol: symbol as String?, tint: Color(nsColor: tint))
  }

  var exit: [String: Any] { info["exit"] as? [String: Any] ?? [:] }

  /// What the inspector says about it.
  func facts(showsServer: Bool, now: Date = .now) -> [HubDetails.Fact] {
    let isEnded = state == .ended
    var facts: [(String, String?)] = []
    if !simulator {
      let started = SRDescribeDuration(now.timeIntervalSince(info["started"] as? Date ?? now))
      facts += [("Checkout", checkout), ("Profile", profile), ("Started", "\(started) ago by \(ownerText)")]
    }
    facts += [("Device", device), ("Memory", isEnded ? nil : SRDescribeMemory(memory)), ("Process", "\(pid)")]
    if !simulator, isEnded || group?.answers != true || instance == nil || showsServer {
      facts.append(("Server", (info["server"] ?? group?.server?["pid"]).map { "\($0)" }))
    }
    facts += [
      ("Ended", (info["ended"] as? Date).map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .medium) }),
      ("Reason", (exit["why"] ?? exit["reason"]) as? String),
      ("Source", exit["where"] as? String),
      ("Problem", problem),
    ]
    if !isEnded, !simulator, instance == nil {
      facts.append(("", "Another version of SimRun has it. Its runs are only listed."))
    }
    return facts.compactMap { name, value in value.flatMap { $0.isEmpty ? nil : HubDetails.Fact(name: name, value: $0) } }
  }
}

/// What the inspector shows. A value, because an SRThing changes in place, which SwiftUI doesn't see.
struct HubDetails: Equatable {
  struct Fact: Equatable {
    var name: String
    var value: String
  }
  struct Log: Equatable {
    var path: String
    var look: Int
  }

  var run: String?
  var title = "Select a run"
  var status: RunStatus?
  var total: String?
  var canOpen: Bool?   // nil: no button
  var quitTitle: String?
  var canQuit = false
  var report: String?
  var facts: [Fact] = []
  var noLog: String?
  var log: Log?

  init(_ runs: [SRThing], showsServer: Bool, now: Date = .now) {
    guard let first = runs.first else {
      return
    }
    let isEnded = first.state == .ended
    if !isEnded {
      quitTitle = SRQuitLabel(runs)
      canQuit = SRCanQuit(runs)
    }
    guard runs.count == 1 else {
      title = SRCount(UInt(runs.count), "run")
      total = isEnded ? nil : SRTotal(runs)
      return
    }
    run = first.identifier
    title = first.name
    status = first.status
    canOpen = isEnded ? nil : first.canOpen
    report = first.exit["report"] as? String
    facts = first.facts(showsServer: showsServer, now: now)
    noLog = first.whyNoLog
    log = first.readableLog.map { Log(path: $0, look: Int(now.timeIntervalSinceReferenceDate / 2)) }
  }
}

/// The inspector.
struct DetailsView: View {
  let details: HubDetails
  let open: () -> Void
  let quit: () -> Void

  var body: some View {
    ScrollView {
      DetailsContent(details: details, open: open, quit: quit)
        .id(details.run)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }
  }
}

private struct DetailsContent: View {
  let details: HubDetails
  let open: () -> Void
  let quit: () -> Void
  @State private var reportIsGone = false
  @State private var tail: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(details.title).font(.title3.weight(.semibold)).textSelection(.enabled)
      if let status = details.status {
        Label {
          Text(reportIsGone ? "The report is no longer available." : status.text)
        } icon: {
          if let symbol = status.symbol {
            Image(systemName: symbol).foregroundStyle(status.tint)
          }
        }
      }
      if let total = details.total {
        Text(total)
      }
      HStack {
        if let canOpen = details.canOpen {
          Button("Open", action: open).disabled(!canOpen)
        }
        if let title = details.quitTitle {
          Button(title, action: quit).disabled(!details.canQuit)
        }
        if let report = details.report {
          Button("Report") { reportIsGone = !NSWorkspace.shared.open(URL(filePath: report)) }
        }
      }
      Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 8) {
        ForEach(details.facts, id: \.name) { fact in
          GridRow {
            Text(fact.name).foregroundStyle(.secondary)
            Text(fact.value).monospacedDigit().textSelection(.enabled)
          }
        }
      }
      if let text = details.noLog ?? tail.map({ "Last log lines\n" + $0 }) {
        Text(text).font(.subheadline.monospaced()).textSelection(.enabled)
      }
    }
    .task(id: details.log) {
      if let log = details.log {
        tail = await lastLogLines(log.path)
      }
    }
  }
}

extension SRThing {
  var whyNoLog: String? {
    if info["attached"] as? Bool == true {
      return "Its output goes to the terminal that started it."
    }
    return info["logReused"] as? Bool == true ? "The log now belongs to a newer run." : nil
  }

  var readableLog: String? { whyNoLog == nil ? info["log"] as? String : nil }
}

@concurrent nonisolated func lastLogLines(_ path: String) async -> String {
  let most = 8192
  guard let file = FileHandle(forReadingAtPath: path), let size = try? file.seekToEnd(),
        (try? file.seek(toOffset: size > most ? size - UInt64(most) : 0)) != nil else {
    return "The log is unavailable."
  }
  var bytes = (try? file.read(upToCount: most)) ?? Data()
  if size > most {   // it starts inside a line, maybe inside a character
    if let newline = bytes.firstIndex(of: UInt8(ascii: "\n")), newline + 1 < bytes.endIndex {
      bytes = bytes[(newline + 1)...]
    } else {
      bytes = bytes.dropFirst(bytes.prefix(3).prefix { $0 & 0xC0 == 0x80 }.count)
    }
  }
  let text = (String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) ?? "").trimmingCharacters(in: .newlines)
  return text.isEmpty ? "No output yet" : text.components(separatedBy: "\n").suffix(8).joined(separator: "\n")
}
