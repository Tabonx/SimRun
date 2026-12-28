import Foundation

/// What `HubPage` is computed from.
@objc(SRHubInput) final class HubInput: NSObject {
  @objc var groups: [SRThings] = []
  @objc var ended: [SRThing] = []
  @objc var ready = false   // the runs, the ended ones and the apps have been read
  @objc var noRuntime = false

  @objc var page = HubPage.allRuns
  @objc var names: [String: String] = [:]   // of the checkouts, by their key
  @objc var search = ""
  @objc var expanded: Set<String> = []

  @objc var app: SRApp?   // whose page it is
  @objc var appSentence: String?
  @objc var appSections: [String] = []
  @objc var appRows: [String: [SRPageRow]] = [:]
}

@objc(SRHubHeader) final class HubHeader: NSObject {
  @objc let text: String
  @objc let isHeading: Bool
  @objc let action: String?

  init(_ text: String, isHeading: Bool = false, action: String? = nil) {
    self.text = text
    self.isHeading = isHeading
    self.action = action
  }
}

@objc(SRHubSection) final class HubSection: NSObject {
  @objc let key: String
  @objc let items: [NSObject]   // runs, or lines of an app's page
  @objc let header: HubHeader?
  @objc let silent: SRThings?   // the server that doesn't answer
  @objc let folded: [SRThing]?   // the unused runs of a checkout, which `items` has only while it is open

  init(_ key: String, items: [NSObject] = [], header: HubHeader? = nil, silent: SRThings? = nil, folded: [SRThing]? = nil) {
    self.key = key
    self.items = items
    self.header = header
    self.silent = silent
    self.folded = folded
  }
}

@objc(SRHubEmpty) final class HubEmpty: NSObject {
  @objc let title: String
  @objc let text: String
  @objc let offersRun: Bool
  @objc let offersXcode: Bool

  init(_ title: String, text: String = "", offersRun: Bool = false, offersXcode: Bool = false) {
    self.title = title
    self.text = text
    self.offersRun = offersRun
    self.offersXcode = offersXcode
  }
}

/// What the window with all runs shows beside its sidebar.
@objc(SRHubPage) final class HubPage: NSObject {
  static let allRuns = "All Runs", unused = "Unused", ended = "Ended"

  @objc let title: String
  @objc let subtitle: String
  @objc let sections: [HubSection]
  @objc let empty: HubEmpty?
  @objc let among: [SRThing]   // what the name of a run has to tell it apart from
  @objc let reviewTitle: String
  @objc let canReview: Bool
  @objc let canRunApp: Bool

  @objc init(_ input: HubInput) {
    let running = input.groups.flatMap { $0.all! }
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
    var count = SRCount(UInt(shown.count - simulators), "run")!
    if simulators > 0 {
      count += " and " + SRCount(UInt(simulators), "simulator")
    }
    return isEnded || shown.isEmpty ? count : "\(count), \(SRTotal(shown)!)"
  }

  fileprivate func sections(_ shown: [SRThing], simulators: [SRThing], running: [SRThing]) -> [HubSection] {
    let inUse = Set(running.filter { !$0.leftBehind }.map { $0.checkoutKey! })
    let folds = (isAll || app != nil) && search.isEmpty
    let isFolded = { (run: SRThing) in folds && run.leftBehind && !inUse.contains(run.checkoutKey) }
    let runs = shown.filter { !$0.simulator }
    let cards = runs.filter { !isFolded($0) }
    let checkouts = Dictionary(grouping: runs.filter(isFolded)) { $0.checkoutKey! }

    var sections = isEnded ? [] : silentServers(shown)
    if app != nil {
      sections.append(HubSection("about", header: appSentence.map { HubHeader($0) }))
      if !shown.isEmpty {
        sections.append(HubSection("Running", header: HubHeader("Running", isHeading: true)))
      }
    }
    if !cards.isEmpty {
      sections.append(HubSection("grid", items: cards))
    }
    for (key, runs) in checkouts.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) {
      let header = HubHeader("\(runs[0].checkout!)   \(runs.count) unused, \(SRTotal(runs)!)", action: "Quit All")
      sections.append(HubSection(key, items: expanded.contains(key) ? runs : [], header: header, folded: runs))
    }
    if !simulators.isEmpty {
      sections.append(HubSection("simulators", items: simulators))
    }
    if app != nil {
      sections += appSections.map { HubSection($0, items: appRows[$0] ?? [], header: HubHeader($0, isHeading: true)) }
    }
    return sections
  }

  private func silentServers(_ shown: [SRThing]) -> [HubSection] {
    groups
      .filter { $0.server != nil && !$0.answers }
      .filter { group in isAll && search.isEmpty || group.all.contains { shown.contains($0) } }
      .sorted { $0.identifier < $1.identifier }
      .map { group in
        let seen = group.lastAnswer.map { " · Last seen \(SRDescribeDuration(-$0.timeIntervalSinceNow)!) ago" } ?? ""
        let header = HubHeader("Server \(group.server["pid"]!) doesn’t answer\(seen)", action: "Force Quit…")
        return HubSection(group.identifier, header: header, silent: group)
      }
  }

  fileprivate var empty: HubEmpty {
    if !ready {
      let servers = groups.filter { $0.server != nil }
      let answered = servers.count { $0.answered }
      return HubEmpty("Looking for runs…", text: servers.isEmpty ? "" : "\(answered) of \(servers.count) have answered")
    }
    if !search.isEmpty {
      return HubEmpty("No matching runs")
    }
    return switch page {
    case HubPage.allRuns where noRuntime: HubEmpty("No iOS Simulator runtime", text: SRGetRuntime, offersXcode: true)
    case HubPage.allRuns: HubEmpty("Nothing is running", text: "Runs show up here by themselves, whoever starts them.", offersRun: true)
    case HubPage.ended: HubEmpty("No ended runs")
    case HubPage.unused: HubEmpty("No unused runs")
    default: HubEmpty("No runs in this checkout")
    }
  }
}
