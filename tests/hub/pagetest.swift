// What the window with all runs shows (hub/page.swift), without a window. It is compiled into the interface's module.
import Foundation

private func expect<T: Equatable>(_ found: T, _ expected: T, _ what: String = "", line: Int = #line) {
  if found != expected {
    print("FAIL pagetest.swift:\(line) \(what): \(found), not \(expected)")
    exit(1)
  }
}

private func server(_ identifier: String, answers: Bool = true, runs: [[String: Any]]) -> SRThings {
  let group = SRThings()
  let details = runs.enumerated().map { index, run in
    ["pid": Int(getpid()), "launchID": "\(identifier)-\(index)", "ready": true, "attached": false, "watched": false, "lastUsed": Date(), "by": "agent"].merging(run) { $1 }
  }
  SRWatch().take(SRLook.now(), apps: details, of: group)
  for (key, value) in ["identifier": identifier, "server": ["pid": 7], "answers": answers, "answered": answers] as [String: Any] {
    group.setValue(value, forKey: key)
  }
  return group
}

private func run(_ title: String, in checkout: String, unused: Bool = false, app: String? = nil) -> [String: Any] {
  var run: [String: Any] = ["title": title, "repository": checkout, "root": "/\(checkout)", "lastUsed": Date(timeIntervalSinceNow: unused ? -3600 : -1)]
  run["bundleID"] = app
  return run
}

private func simulator() -> SRThings {
  let group = server("simulators", runs: [["title": "iPhone", "device": "iPhone", "started": Date()]])
  group.all[0].setValue(true, forKey: "simulator")
  group.setValue(nil, forKey: "server")
  return group
}

private func page(_ groups: [SRThings], _ change: (HubInput) -> Void = { _ in }) -> HubPage {
  let input = HubInput()
  input.groups = groups
  input.ready = true
  change(input)
  return HubPage(input)
}

private func names(_ section: HubSection) -> [String] {
  section.items.map { ($0 as? SRThing)?.name ?? ($0 as! SRPageRow).title }
}

@main struct PageTest {
  static func main() {
    folds()
    filters()
    silentServers()
    pageOfAnApp()
    emptyStates()
  }

  static func folds() {
    let runs = server("a", runs: [run("Left", in: "old", unused: true), run("Idle", in: "busy", unused: true), run("Used", in: "busy")])
    var all = page([runs, simulator()])
    let old = runs.all[0].checkoutKey!
    expect(all.sections.map(\.key), ["grid", old, "simulators"])
    expect(all.sections.map(names), [["Idle", "Used"], [], ["iPhone"]], "a checkout folds only when all its runs are unused")
    expect(all.sections[1].folded?.count, 1)
    expect(all.sections[1].header?.text.hasPrefix("old   1 unused, "), true)
    expect(all.sections[1].header?.action, "Quit All")
    expect(all.subtitle.hasPrefix("3 runs and 1 simulator, "), true, all.subtitle)
    expect(all.reviewTitle, "Review 2 Unused…")
    expect(all.canReview, true)

    all = page([runs]) { $0.expanded = [old] }
    expect(names(all.sections[1]), ["Left"], "an open checkout")
    all = page([runs]) { $0.search = "left" }
    expect(all.sections.map(names), [["Left"]], "a search unfolds")
    expect(page([runs]) { $0.page = HubPage.unused }.sections.map(names), [["Idle", "Left"]])
  }

  static func filters() {
    let runs = server("a", runs: [run("One", in: "x"), run("Two", in: "y")])
    let key = runs.all[1].checkoutKey!
    let checkout = page([runs, simulator()]) {
      $0.page = key
      $0.names = [key: "y (work)"]
    }
    expect(checkout.sections.map(names), [["Two"]])
    expect(checkout.title, "y (work)")
    expect(checkout.canReview, false)
    expect(checkout.reviewTitle, "Review Unused…")

    let ended = page([runs]) {
      $0.page = HubPage.ended
      $0.ended = ["B", "A"].map { SRThing.ended(["launchID": $0, "title": $0])! }
    }
    expect(ended.sections.map(names), [["B", "A"]], "ended runs keep their order")
    expect(ended.subtitle, "2 runs")
  }

  static func silentServers() {
    let silent = server("b", answers: false, runs: [run("Lost", in: "x")]), other = server("a", runs: [run("Fine", in: "y")])
    silent.setValue(Date(timeIntervalSinceNow: -120), forKey: "lastAnswer")
    let all = page([silent, other])
    expect(all.sections.map(\.key), ["b", "grid"])
    expect(all.sections[0].header?.text, "Server 7 doesn’t answer · Last seen \(SRDescribeDuration(120)!) ago")
    expect(all.sections[0].header?.action, "Force Quit…")
    expect(page([silent, other]) { $0.search = "fine" }.sections.map(\.key), ["grid"], "a server without a match")
    expect(page([silent, other]) { $0.search = "lost" }.sections.map(\.key), ["b", "grid"])
    expect(page([silent]) { $0.page = HubPage.ended }.sections.count, 0)
    expect(page([server("b", answers: false, runs: [])]).empty == nil, true, "it can be forced to quit without runs")
  }

  static func pageOfAnApp() {
    let runs = server("a", runs: [run("Mine", in: "x", app: "dev.mine"), run("Other", in: "x", app: "dev.other")])
    let row = SRPageRow()
    row.identifier = "/Mine.app"
    row.title = "x, main"
    func show(_ groups: [SRThings]) -> HubPage {
      page(groups) {
        $0.app = SRApp(named: "Mine", identifier: "dev.mine")
        $0.page = "app:dev.mine"
        $0.appSentence = "No build."
        $0.appSections = ["Builds"]
        $0.appRows = ["Builds": [row]]
      }
    }
    let mine = show([runs])
    expect(mine.sections.map(\.key), ["about", "Running", "grid", "Builds"])
    expect(mine.sections.map(names), [[], [], ["Mine"], ["x, main"]])
    expect(mine.sections.map { $0.header?.text }, ["No build.", "Running", nil, "Builds"])
    expect(mine.sections.map { $0.header?.isHeading }, [false, true, nil, true])
    expect([mine.title, mine.subtitle], ["Mine", "dev.mine"])
    expect(mine.canRunApp, false, "there is no build")
    expect(show([]).sections.map(\.key), ["about", "Builds"])
  }

  static func emptyStates() {
    func empty(_ groups: [SRThings] = [], _ change: (HubInput) -> Void) -> [String] {
      let empty = page(groups, change).empty!
      return [empty.title, empty.text, empty.offersXcode ? "Open Xcode" : empty.offersRun ? "Run App…" : ""]
    }
    let silent = server("b", answers: false, runs: []), fine = server("a", runs: [run("Fine", in: "y")])
    expect(empty([silent, fine]) { $0.ready = false }, ["Looking for runs…", "1 of 2 have answered", ""])
    expect(empty { $0.ready = false }, ["Looking for runs…", "", ""])
    expect(empty { _ in }, ["Nothing is running", "Runs show up here by themselves, whoever starts them.", "Run App…"])
    expect(empty { $0.noRuntime = true }, ["No iOS Simulator runtime", SRGetRuntime, "Open Xcode"])
    expect(empty([fine]) { $0.search = "nothing" }, ["No matching runs", "", ""])
    expect(empty([fine]) { $0.page = HubPage.unused }, ["No unused runs", "", ""])
    expect(empty { $0.page = HubPage.ended }, ["No ended runs", "", ""])
    expect(empty { $0.page = "x\n/x" }, ["No runs in this checkout", "", ""])
  }
}
