import SwiftUI

/// What the sidebar of the window with all runs lists.
struct HubSidebar {
  struct Row: Identifiable {
    var page: String
    var title: String
    var count: Int?
    var symbol: String
    var icon: NSImage?
    var tip: String

    var id: String { page }
  }

  private static let mostApps = 8

  var runs: [Row] = []
  var checkouts: [Row] = []
  var apps: [Row] = []
  var moreApps = 0
  var selection: String

  static func page(of app: SRApp) -> String { "app:" + app.identifier }
  static func isCheckout(_ page: String) -> Bool { page.contains("\n") }

  init(selection: String) {
    self.selection = selection
  }

  /// `apps`: the last used first. A selected checkout stays when its last run ends.
  init(running: [SRThing], ended: Int, names: [String: String], apps: [SRApp], showsAllApps: Bool, selection: String) {
    let runs = running.filter { !$0.simulator }
    var counts = Dictionary(grouping: runs) { $0.checkoutKey }.mapValues(\.count)
    if Self.isCheckout(selection) {
      counts[selection, default: 0] += 0
    }
    self.runs = [
      Row(page: HubPage.allRuns, title: HubPage.allRuns, count: runs.count, symbol: "square.grid.2x2", tip: HubPage.allRuns),
      Row(page: HubPage.unused, title: HubPage.unused, count: running.count { $0.leftBehind }, symbol: "moon.zzz", tip: HubPage.unused),
      Row(page: HubPage.ended, title: HubPage.ended, count: ended, symbol: "clock.arrow.circlepath", tip: HubPage.ended),
    ]
    checkouts = counts
      .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
      .map { Row(page: $0.key, title: names[$0.key] ?? $0.key, count: $0.value, symbol: "arrow.triangle.branch", tip: $0.key) }

    let sameName = Dictionary(grouping: apps) { $0.name }
    let shown = apps.enumerated()
      .filter { showsAllApps || $0.offset < Self.mostApps || Self.page(of: $0.element) == selection }
      .map(\.element)
    moreApps = apps.count - shown.count
    self.apps = shown
      .map { app in
        let title = sameName[app.name, default: []].count > 1 ? "\(app.name) (\(app.identifier))" : app.name
        return Row(page: Self.page(of: app), title: title, symbol: "app.dashed", icon: app.builds.first?.app.icon, tip: app.identifier)
      }
      .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

    let isListed = (self.runs + checkouts + self.apps).contains { $0.page == selection }
    self.selection = isListed ? selection : HubPage.allRuns
  }

  /// Those with a build, and those that run without one.
  static func apps(_ built: [SRApp], running: [SRThing]) -> [SRApp] {
    var known = Set(built.map { $0.identifier })
    return built + running.compactMap { run in
      guard !run.simulator, let identifier = run.appIdentifier, known.insert(identifier).inserted else {
        return nil
      }
      return SRApp(named: run.name, identifier: identifier)
    }
  }
}

struct SidebarView: View {
  let sidebar: HubSidebar
  let select: (String) -> Void
  let showAllApps: () -> Void

  private static let more = "more apps"

  var body: some View {
    List(selection: Binding { sidebar.selection } set: { page in
      page == Self.more ? showAllApps() : page.map(select)
    }) {
      ForEach(sidebar.runs, content: label)
      if !sidebar.checkouts.isEmpty {
        Section("Checkouts") {
          ForEach(sidebar.checkouts, content: label)
        }
      }
      if !sidebar.apps.isEmpty {
        Section("Apps") {
          ForEach(sidebar.apps, content: label)
          if sidebar.moreApps > 0 {
            Text("Show \(sidebar.moreApps) More").foregroundStyle(.secondary).tag(Self.more)
          }
        }
      }
    }
    .listStyle(.sidebar)
    .accessibilityLabel("Runs")
  }

  private func label(_ row: HubSidebar.Row) -> some View {
    Label {
      Text(row.title).lineLimit(1).truncationMode(.middle)
    } icon: {
      if let icon = row.icon {
        Image(nsImage: icon).resizable().scaledToFit().frame(width: 18, height: 18)
      } else {
        Image(systemName: row.symbol)
      }
    }
    .badge(row.count.map { Text(verbatim: "\($0)") })
    .help(row.tip)
  }
}
