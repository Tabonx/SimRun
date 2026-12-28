import Foundation

/// What `HubPage` is computed from.
struct HubInput {
  var groups: [SRThings] = []
  var ended: [SRThing] = []
  var ready = false   // the runs, the ended ones and the apps have been read
  var noRuntime = false

  var page = HubPage.allRuns
  var names: [String: String] = [:]   // of the checkouts, by their key
  var search = ""
  var expanded: Set<String> = []

  var app: SRApp?   // whose page it is
  var appSentence: String?
  var appSections: [String] = []
  var appRows: [String: [SRPageRow]] = [:]
}

enum HubItem: Equatable {
  case run(SRThing)
  case line(SRPageRow)   // of an app's page
}

struct HubHeader {
  var text: String
  var isHeading = false
  var action: String?
}

struct HubSection {
  var key: String
  var items: [HubItem] = []
  var header: HubHeader?
  var silent: SRThings?   // the server that doesn't answer
  var folded: [SRThing]?   // the unused runs of a checkout, which `items` has only while it is open
}

struct HubEmpty {
  var title: String
  var text = ""
  var offersRun = false
  var offersXcode = false
}

/// What the window with all runs shows beside its sidebar.
struct HubPage {
  static let allRuns = "All Runs", unused = "Unused", ended = "Ended"

  let title: String
  let subtitle: String
  let sections: [HubSection]
  let empty: HubEmpty?
  let among: [SRThing]   // what the name of a run has to tell it apart from
  let reviewTitle: String
  let canReview: Bool
  let canRunApp: Bool

  init(_ input: HubInput) {
    let running = input.groups.flatMap { $0.all }
    let leftBehind = running.count { $0.leftBehind }
    let isEnded = input.page == Self.ended
    among = isEnded ? input.ended : SRSortedRuns(running)
    let shown = input.ready ? among.filter { input.shows($0) } : []
    let simulators = shown.filter(\.simulator)

    title = input.app?.name ?? input.names[input.page] ?? input.page
    subtitle = input.subtitle(shown, simulators: simulators.count)
    sections = input.ready ? input.sections(shown, simulators: simulators, running: running) : []
    empty = sections.isEmpty ? input.empty : nil
    reviewTitle = leftBehind > 0 ? "Review \(leftBehind) Unused…" : "Review Unused…"
    canReview = input.ready && leftBehind > 0
    canRunApp = !(input.app?.builds ?? []).isEmpty
  }
}

extension HubInput {
  private var isAll: Bool { page == HubPage.allRuns }
  private var isEnded: Bool { page == HubPage.ended }

  fileprivate func shows(_ run: SRThing) -> Bool {
    guard run.matches(search) else {
      return false
    }
    if let app {
      return app.identifier == run.appIdentifier
    }
    return switch page {
    case HubPage.allRuns, HubPage.ended: true
    case HubPage.unused: run.leftBehind
    default: !run.simulator && page == run.checkoutKey
    }
  }

  fileprivate func subtitle(_ shown: [SRThing], simulators: Int) -> String {
    if !ready {
      return ""
    }
    if let app {
      return app.identifier
    }
    var count = SRCount(UInt(shown.count - simulators), "run")
    if simulators > 0 {
      count += " and " + SRCount(UInt(simulators), "simulator")
    }
    return isEnded || shown.isEmpty ? count : "\(count), \(SRTotal(shown))"
  }

  fileprivate func sections(_ shown: [SRThing], simulators: [SRThing], running: [SRThing]) -> [HubSection] {
    let inUse = Set(running.filter { !$0.leftBehind }.map { $0.checkoutKey })
    let folds = (isAll || app != nil) && search.isEmpty
    let isFolded = { (run: SRThing) in folds && run.leftBehind && !inUse.contains(run.checkoutKey) }
    let runs = shown.filter { !$0.simulator }
    let cards = runs.filter { !isFolded($0) }
    let checkouts = Dictionary(grouping: runs.filter(isFolded)) { $0.checkoutKey }

    var sections = isEnded ? [] : silentServers(shown)
    if app != nil {
      sections.append(HubSection(key: "about", header: appSentence.map { HubHeader(text: $0) }))
      if !shown.isEmpty {
        sections.append(HubSection(key: "Running", header: HubHeader(text: "Running", isHeading: true)))
      }
    }
    if !cards.isEmpty {
      sections.append(HubSection(key: "grid", items: cards.map(HubItem.run)))
    }
    for (key, runs) in checkouts.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) {
      let header = HubHeader(text: "\(runs[0].checkout)   \(runs.count) unused, \(SRTotal(runs))", action: "Quit All")
      sections.append(HubSection(key: key, items: expanded.contains(key) ? runs.map(HubItem.run) : [], header: header, folded: runs))
    }
    if !simulators.isEmpty {
      sections.append(HubSection(key: "simulators", items: simulators.map(HubItem.run)))
    }
    if app != nil {
      sections += appSections.map { HubSection(key: $0, items: (appRows[$0] ?? []).map(HubItem.line), header: HubHeader(text: $0, isHeading: true)) }
    }
    return sections
  }

  private func silentServers(_ shown: [SRThing]) -> [HubSection] {
    groups
      .filter { $0.server != nil && !$0.answers }
      .filter { group in isAll && search.isEmpty || group.all.contains { shown.contains($0) } }
      .sorted { $0.identifier < $1.identifier }
      .map { group in
        let seen = group.lastAnswer.map { " · Last seen \(SRDescribeDuration(-$0.timeIntervalSinceNow)) ago" } ?? ""
        let header = HubHeader(text: "Server \(group.server!["pid"]!) doesn’t answer\(seen)", action: "Force Quit…")
        return HubSection(key: group.identifier, header: header, silent: group)
      }
  }

  fileprivate var empty: HubEmpty {
    if !ready {
      let servers = groups.filter { $0.server != nil }
      let answered = servers.count { $0.answered }
      return HubEmpty(title: "Looking for runs…", text: servers.isEmpty ? "" : "\(answered) of \(servers.count) have answered")
    }
    if !search.isEmpty {
      return HubEmpty(title: "No matching runs")
    }
    return switch page {
    case HubPage.allRuns where noRuntime: HubEmpty(title: "No iOS Simulator runtime", text: SRGetRuntime, offersXcode: true)
    case HubPage.allRuns: HubEmpty(title: "Nothing is running", text: "Runs show up here by themselves, whoever starts them.", offersRun: true)
    case HubPage.ended: HubEmpty(title: "No ended runs")
    case HubPage.unused: HubEmpty(title: "No unused runs")
    default: HubEmpty(title: "No runs in this checkout")
    }
  }
}
