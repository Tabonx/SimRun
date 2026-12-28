import SwiftUI

/// What to ask before these runs quit. `reasons` is empty when there is nothing to ask.
struct QuitQuestion {
  var live: [SRThing]
  var skipped: [SRThing]
  var reasons: [String] = []
  var verb: String

  init(_ runs: [SRThing]) {
    live = runs.filter { $0.canQuit }
    skipped = runs.filter { !$0.canQuit && $0.state != .ended }
    let forced = live.count { $0.overdue }
    verb = forced == live.count ? "Force Quit" : SRQuitTitle(live)

    let usedByAgents = live.count { $0.agent && $0.needsConfirmation }
    if usedByAgents > 0 {
      reasons.append("An agent used \(usedByAgents) of these runs in the last 15 minutes.")
    }
    let awaited = live.count { $0.info["attached"] as? Bool == true }
    if awaited > 0 {
      reasons.append("A terminal is waiting for \(awaited). Its command will end too.")
    }
    let simulators = live.count { $0.simulator && $0.usedNow }
    if simulators > 0 {
      reasons.append("\(SRCount(UInt(simulators), "simulator")) in use.")
    }
    if forced > 0 {
      reasons.append("\(SRCount(UInt(forced), "run")) will be forced to quit.")
    }
  }

  var lines: [String] {
    live.map(\.details) + (skipped.isEmpty ? [] : ["\nWill skip"] + skipped.map(\.details))
  }
}

/// What the window does with runs, and what it asks first.
final class RunActions {
  private let watch: SRWatch
  private let window: NSWindow

  init(watch: SRWatch, window: NSWindow) {
    self.watch = watch
    self.window = window
  }

  private var canAsk: Bool { window.isVisible && window.attachedSheet == nil }

  func quit(_ runs: [SRThing]) {
    guard !runs.isEmpty, window.attachedSheet == nil else {
      return
    }
    watch.recheck(runs) { [self] in
      guard canAsk else {
        return
      }
      let question = QuitQuestion(runs)
      let quit = { [watch] in
        for run in question.live {
          if run.overdue {
            watch.force(run)
          } else {
            watch.stop(run)
          }
        }
      }
      if !question.reasons.isEmpty {
        ask(question.verb + "?", question.reasons.joined(separator: "\n"), about: question.lines, verb: question.verb, then: quit)
        return
      }
      quit()
      if !question.skipped.isEmpty {
        ask("Couldn’t quit these runs", "They may already be quitting or their server can’t quit them.", about: question.skipped.map(\.details))
      }
    }
  }

  func forceServer(_ server: SRThings) {
    ask("Force server \(server.server?["pid"] ?? "") to quit?", "All its runs will end. These are the last known runs. There may be more.",
        about: server.all.map(\.details), verb: "Force Quit") { [watch] in
      watch.forceServer(server)
    }
  }

  func quitUnused(_ runs: [SRThing]) {
    watch.stopUnused(runs) { [self] kept in
      if !kept.isEmpty {
        ask("Kept running", "These were in use again or didn’t confirm that they quit.", about: kept.map(\.details))
      }
    }
  }

  func review(_ unused: [SRThing]) {
    guard !unused.isEmpty, window.attachedSheet == nil else {
      return
    }
    let runs = SRSortedRuns(unused)
    let alert = SRAlert("Review Unused", "No one is watching these runs and nobody has used them for 15 minutes. Simulator use is estimated.")
    let quit = alert.addButton(withTitle: "Quit")
    alert.addButton(withTitle: "Cancel")
    var chosen: [SRThing] = []
    let choose = { (checked: Set<String>) in
      chosen = runs.filter { checked.contains($0.identifier) }
      quit.isEnabled = !chosen.isEmpty
      quit.title = chosen.isEmpty ? "Quit" : SRQuitTitle(chosen)
    }
    let checked = Set(runs.filter { !$0.simulator }.map(\.identifier))
    choose(checked)
    alert.accessoryView = scrolling(ReviewList(runs: runs, checked: checked, choose: choose), upTo: 260)
    alert.beginSheetModal(for: window) { [self] response in
      if response == .alertFirstButtonReturn {
        quitUnused(chosen)
      }
    }
  }

  private func ask(_ question: String, _ text: String, about lines: [String], verb: String? = nil, then act: @escaping () -> Void = {}) {
    guard canAsk else {
      return
    }
    let alert = SRAlert(question, text)
    if !lines.isEmpty {
      alert.accessoryView = scrolling(Text(lines.joined(separator: "\n")).padding(.horizontal, 6), upTo: 220)
    }
    if let verb {
      alert.addButton(withTitle: verb).hasDestructiveAction = true
      alert.addButton(withTitle: "Cancel")
    }
    alert.beginSheetModal(for: window) { response in
      if verb != nil, response == .alertFirstButtonReturn {
        act()
      }
    }
  }

  private func scrolling(_ content: some View, upTo most: CGFloat) -> NSView {
    let content = content.fixedSize(horizontal: false, vertical: true).frame(width: 448, alignment: .leading)
    let height = NSHostingView(rootView: content).fittingSize.height
    let view = NSHostingView(rootView: ScrollView { content.frame(maxWidth: .infinity, alignment: .leading) })
    view.frame = NSRect(x: 0, y: 0, width: 468, height: min(height, most))
    return view
  }
}

private struct ReviewList: View {
  let runs: [SRThing]
  @State var checked: Set<String>
  let choose: (Set<String>) -> Void

  var body: some View {
    VStack(spacing: 10) {
      ForEach(runs, id: \.identifier) { run in
        Toggle(isOn: Binding { checked.contains(run.identifier) } set: { isOn in
          if isOn {
            checked.insert(run.identifier)
          } else {
            checked.remove(run.identifier)
          }
          choose(checked)
        }) {
          HStack {
            Text(run.name)
            Spacer()
            Text(SRDescribeMemory(run.memory)).monospacedDigit()
          }
          Text("\(run.origin) · \(SRDescribeDuration(run.unused))")
        }
      }
    }
    .toggleStyle(.checkbox)
  }
}

private extension SRThing {
  var origin: String {
    simulator ? "Simulator · \(device) · \(info["udid"] ?? "")"
      : "\(checkout) · \(profile) · \(agent ? "agent" : "you") · \(device) · Server \(group?.server?["pid"] ?? "")"
  }
}
