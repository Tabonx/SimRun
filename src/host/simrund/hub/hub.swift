import SwiftUI

/// The window with all runs, whoever started them.
@objc(SRHub) final class Hub: NSObject {
  @objc static let shared = Hub(watch: SRWatch())
  /// The details of a crash. The object is the launch ID.
  @objc static let showedCrash = Notification.Name("SRHubShowedCrash")

  @objc let watch: SRWatch
  @objc let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 708),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
  let history = RunHistory()
  let apps = SRApps()
  let appPage: SRAppPage
  let grid = HubGrid()
  private(set) var page = HubPage(HubInput())
  private(set) var sidebar = HubSidebar(selection: UserDefaults.standard.string(forKey: "RunSidebar") ?? HubPage.allRuns)

  private let actions: RunActions
  private var chooser: Chooser!
  private let sidebarView = NSHostingController(rootView: AnyView(EmptyView()))
  private let detailsView = NSHostingController(rootView: AnyView(EmptyView()))
  private let emptyView = NSHostingView(rootView: AnyView(EmptyView()))
  private let split = NSSplitViewController()
  let inspector: NSSplitViewItem
  private let review = NSButton(title: "Review Unused…", target: nil, action: #selector(reviewUnused))
  private(set) var search: NSSearchToolbarItem?
  private var menu: NSMenuItem?

  private var app: SRApp?   // whose page it is
  private var expanded: Set<String> = []
  private var showsAllApps = false
  private var showsServer = false
  private var isReady = false
  private var isReloading = false
  private var willRefresh = false
  private var reviewsWhenReady = false
  var showsWhenRead: String?

  @objc init(watch: SRWatch) {
    self.watch = watch
    actions = RunActions(watch: watch, window: window)
    appPage = SRAppPage(window: window)
    inspector = NSSplitViewItem(inspectorWithViewController: detailsView)
    super.init()
    chooser = Chooser(apps: apps) { [weak self] build, with in self?.choose(build, with: with) }
    let refresh = { [weak self] in self?.refreshSoon() ?? () }
    watch.onChange = refresh
    history.onChange = refresh
    apps.onChange = refresh
    appPage.onChange = refresh
    watch.wantsPicture = { [weak self] run in self?.isVisible(run) ?? false }
    setUpGrid()
    setUpWindow()
    self.refresh()
  }

  private func setUpGrid() {
    let layout = NSCollectionViewFlowLayout()
    layout.itemSize = HubCard.size
    layout.minimumInteritemSpacing = 16
    layout.minimumLineSpacing = 6
    grid.collectionViewLayout = layout
    grid.backgroundColors = [.clear]
    grid.isSelectable = true
    grid.allowsMultipleSelection = true
    grid.allowsEmptySelection = true
    grid.setAccessibilityLabel("Runs and simulators")
    grid.open = { [weak self] in self?.openSelection(nil) }
    grid.quit = { [weak self] in self?.quitSelection(nil) }
    grid.context = { [weak self] in self?.contextMenu() }
    grid.register(HubCard.self, forItemWithIdentifier: .run)
    grid.register(SRPageLine.self, forItemWithIdentifier: .line)
    grid.register(HubHeaderView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: .header)
    grid.delegate = self
    grid.dataSource = self
  }

  private func setUpWindow() {
    let scroll = NSScrollView()
    scroll.documentView = grid
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    let center = NSViewController()
    center.view = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 708))
    emptyView.sizingOptions = []
    for view in [scroll, emptyView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      center.view.addSubview(view)
      NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: center.view.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: center.view.trailingAnchor),
        view.topAnchor.constraint(equalTo: center.view.safeAreaLayoutGuide.topAnchor),
        view.bottomAnchor.constraint(equalTo: center.view.bottomAnchor),
      ])
    }

    sidebarView.sizingOptions = []
    detailsView.sizingOptions = []
    let side = NSSplitViewItem(sidebarWithViewController: sidebarView)
    side.minimumThickness = 220
    side.maximumThickness = 340
    side.canCollapse = true
    inspector.minimumThickness = 270
    inspector.maximumThickness = 270
    inspector.canCollapse = true
    inspector.isCollapsed = true
    split.addSplitViewItem(side)
    split.addSplitViewItem(NSSplitViewItem(viewController: center))
    split.addSplitViewItem(inspector)

    window.title = HubPage.allRuns
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.registerForDraggedTypes([.fileURL])
    window.contentViewController = split
    split.splitView.setPosition(220, ofDividerAt: 0)
    split.splitView.autosaveName = "RunColumns"
    review.target = self
    review.bezelStyle = .toolbar
    let toolbar = NSToolbar(identifier: "Runs")
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    window.toolbarStyle = .unified
    window.toolbar = toolbar
    window.minSize = NSSize(width: 840, height: 520)
    window.setFrame(NSRect(x: 0, y: 0, width: 1180, height: 760), display: false)
    window.center()
    window.setFrameAutosaveName("Overview")
    window.initialFirstResponder = grid
  }

  // MARK: What it shows

  @objc(showInFront:) func show(inFront: Bool) {
    if window.isVisible || window.isMiniaturized, !inFront {
      return
    }
    watch.watching = true
    refresh()
    SROpenWindow(window, inFront)
  }

  /// The details of that run.
  @objc func showEnded(_ launchID: String) {
    show(inFront: true)
    search?.searchField.stringValue = ""
    select(page: HubPage.ended, remember: false)
    showsWhenRead = launchID
    refresh()
  }

  func select(page: String, remember: Bool = true) {
    sidebar.selection = page
    if remember {
      UserDefaults.standard.set(page, forKey: "RunSidebar")
    }
    showsWhenRead = nil
    grid.selectionIndexPaths = []
    grid.scroll(.zero)
    refresh()
    window.makeFirstResponder(grid)
  }

  private func refreshSoon() {
    guard !willRefresh else {
      return
    }
    willRefresh = true
    DispatchQueue.main.async { [self] in
      willRefresh = false
      if watch.watching {
        refresh()
      }
    }
  }

  func refresh() {
    let groups = watch.groups
    let running = groups.flatMap(\.all)
    if watch.watching {
      history.update(groups)
      apps.lookBeside(history.folders)
    }
    chooser.refresh()
    showsServer = groups.count { $0.server != nil } > 1
    isReady = isReady || watch.ready && history.ended != nil && apps.all != nil
    let ended = history.ended ?? []
    let names = SRNameCheckouts(running + ended, HubSidebar.isCheckout(sidebar.selection) ? sidebar.selection : nil)
    let known = HubSidebar.apps(apps.all ?? [], running: running)
    if isReady, apps.all != nil {
      sidebar = HubSidebar(running: running, ended: ended.count, names: names, apps: known, showsAllApps: showsAllApps, selection: sidebar.selection)
    }
    sidebarView.rootView = AnyView(SidebarView(sidebar: sidebar) { [weak self] in
      self?.select(page: $0)
    } showAllApps: { [weak self] in
      DispatchQueue.main.async {
        self?.showsAllApps = true
        self?.refresh()
      }
    })

    app = known.last { HubSidebar.page(of: $0) == sidebar.selection }
    var input = HubInput(groups: groups, ended: ended, ready: isReady, noRuntime: apps.noRuntime, page: sidebar.selection, names: names,
                         search: search?.searchField.stringValue ?? "", expanded: expanded, app: app)
    if let app {
      appPage.show(app)
      input.appSentence = appPage.sentence
      input.appSections = appPage.sections ?? []
      input.appRows = appPage.rows ?? [:]
    }
    show(HubPage(input))

    if reviewsWhenReady, watch.ready {
      reviewsWhenReady = false
      actions.review(watch.leftBehind)
    }
    if isReady, let run = ended.first(where: { $0.identifier == showsWhenRead }) {
      showsWhenRead = nil
      open(run)
      grid.scrollToItems(at: grid.selectionIndexPaths, scrollPosition: .centeredVertically)
    }
  }

  private func show(_ new: HubPage) {
    let selected = Set(selection.map(\.identifier))
    let isOther = page.sections.map(\.key) != new.sections.map(\.key) || page.sections.map(\.items) != new.sections.map(\.items)
    page = new
    if isOther {
      isReloading = true
      grid.selectionIndexPaths = []
      grid.reloadData()
      select(runs: selected)
      isReloading = false
    }
    for path in grid.indexPathsForVisibleItems() {
      fill(grid.item(at: path), at: path)
    }
    for path in grid.indexPathsForVisibleSupplementaryElements(ofKind: NSCollectionView.elementKindSectionHeader) {
      fill(grid.supplementaryView(forElementKind: NSCollectionView.elementKindSectionHeader, at: path) as? HubHeaderView, at: path.section)
    }
    selectionChanged()

    window.title = page.title
    window.subtitle = page.subtitle
    review.title = page.reviewTitle
    review.isEnabled = page.canReview
    arrangeToolbar()
    emptyView.isHidden = page.empty == nil
    emptyView.rootView = AnyView(page.empty.map { EmptyPage(empty: $0, isBusy: !isReady && watch.watching) })
  }

  // MARK: Commands

  @objc func reviewUnused() {
    show(inFront: true)
    reviewsWhenReady = true
    refresh()
  }

  /// Run App…
  @objc func chooseApp() {
    show(inFront: true)
    chooser.show(on: window)
  }

  /// The Run sheet, here if this window is in front of the person.
  @objc(runWith:) func run(with run: Run) {
    let isHere = run.replaces == nil && window.isVisible && !window.isMiniaturized && window.attachedSheet == nil
    if isHere {
      show(inFront: true)
    }
    RunSheet.show(run, builds: apps.app(withIdentifier: run.build.identifier)?.builds ?? [], on: isHere ? window : nil)
  }

  private func choose(_ build: SRBuild, with: Bool) {
    let run = Run(build: build)
    if with {
      self.run(with: run)
    } else {
      run.start()
    }
  }

  @objc private func runNewest(_ sender: Any?) {
    app?.builds.first.map { choose($0, with: false) }
  }

  @objc private func runNewestWith(_ sender: Any?) {
    app?.builds.first.map { choose($0, with: true) }
  }

  @objc func toggleDetails(_ sender: Any?) {
    inspector.isCollapsed.toggle()
    selectionChanged()
  }

  @objc private func openSelection(_ sender: Any?) {
    let runs = targets(of: sender)
    if runs.count == 1 {
      open(runs[0])
    }
  }

  @objc private func quitSelection(_ sender: Any?) {
    quit(targets(of: sender))
  }

  /// A context menu acts on the runs it was opened for, though the selection can change under it.
  private func targets(of sender: Any?) -> [SRThing] {
    (sender as? NSMenuItem)?.representedObject as? [SRThing] ?? selection
  }

  @objc private func findRun(_ sender: Any?) {
    search?.beginSearchInteraction()
  }

  private func open(_ run: SRThing) {
    if run.state == .ended {
      select(runs: [run.identifier])
      inspector.isCollapsed = false
      selectionChanged()
    } else {
      watch.open(run)
    }
  }

  private func quit(_ runs: [SRThing]) {
    if SRCanQuit(runs) {
      actions.quit(runs)
    }
  }

  // MARK: The selection

  var selection: [SRThing] {
    grid.selectionIndexPaths.sorted().compactMap(run)
  }

  private func item(at path: IndexPath) -> HubItem? {
    guard page.sections.indices.contains(path.section), page.sections[path.section].items.indices.contains(path.item) else {
      return nil
    }
    return page.sections[path.section].items[path.item]
  }

  private func run(at path: IndexPath) -> SRThing? {
    if case .run(let run) = item(at: path) {
      return run
    }
    return nil
  }

  private func select(runs identifiers: Set<String>) {
    grid.selectionIndexPaths = Set(page.sections.indices.flatMap { section in
      page.sections[section].items.indices.map { IndexPath(item: $0, section: section) }
    }.filter { path in run(at: path).map { identifiers.contains($0.identifier) } ?? false })
  }

  private func selectionChanged() {
    guard !isReloading else {
      return
    }
    let runs = inspector.isCollapsed ? [] : selection
    detailsView.rootView = AnyView(DetailsView(details: HubDetails(runs, showsServer: showsServer)) { [weak self] in
      self?.open(runs[0])
    } quit: { [weak self] in
      self?.quit(runs)
    })
    if runs.count == 1, runs[0].state == .ended, runs[0].info["crashed"] as? Bool == true {
      NotificationCenter.default.post(name: Self.showedCrash, object: runs[0].identifier)
    }
  }

  private func isVisible(_ run: SRThing) -> Bool {
    grid.indexPathsForVisibleItems().contains { path in
      self.run(at: path) === run && grid.item(at: path)?.view.frame.intersects(grid.visibleRect) == true
    }
  }

  func contextMenu() -> NSMenu {
    let runs = selection
    let menu = NSMenu()
    menu.autoenablesItems = false
    if runs.count == 1, runs[0].canOpen || runs[0].state == .ended {
      menu.addItem(withTitle: runs[0].canOpen ? "Open" : "Show Details", action: #selector(openSelection), keyEquivalent: "")
    }
    if SRCanQuit(runs) {
      menu.addItem(withTitle: SRQuitLabel(runs), action: #selector(quitSelection), keyEquivalent: "")
    }
    for item in menu.items {
      item.target = self
      item.representedObject = runs
    }
    return menu
  }
}

private struct EmptyPage: View {
  let empty: HubEmpty
  let isBusy: Bool

  var body: some View {
    VStack(spacing: 8) {
      if isBusy {
        ProgressView().controlSize(.small)
      }
      Text(empty.title).font(.title2.weight(.semibold))
      if !empty.text.isEmpty {
        Text(empty.text).foregroundStyle(.secondary).multilineTextAlignment(.center)
      }
      if empty.offersRun {
        Button("Run App…") { SRInterface.shared.runApp(nil) }
      } else if empty.offersXcode {
        Button("Open Xcode") { SRInterface.shared.openXcode(nil) }
      }
    }
    .frame(maxWidth: 360, maxHeight: .infinity)
  }
}

// MARK: - The grid

private extension NSUserInterfaceItemIdentifier {
  static let run = Self("run"), line = Self("line"), header = Self("header")
}

final class HubGrid: NSCollectionView {
  var open: () -> Void = {}
  var quit: () -> Void = {}
  var context: () -> NSMenu? = { nil }

  override func accessibilityChildren() -> [Any]? {
    let kind = NSCollectionView.elementKindSectionHeader
    let children = super.accessibilityChildren() ?? []
    let headers = indexPathsForVisibleSupplementaryElements(ofKind: kind).compactMap { supplementaryView(forElementKind: kind, at: $0) }
    return children + headers.filter { header in !children.contains { $0 as AnyObject === header } }
  }

  override func keyDown(with event: NSEvent) {
    switch event.specialKey {
    case .delete, .deleteForward, .backspace:
      event.isARepeat ? () : quit()
    case .carriageReturn, .enter:
      event.isARepeat ? () : open()
    default:
      super.keyDown(with: event)
    }
  }

  @objc func delete(_ sender: Any?) {
    quit()
  }

  override func setFrameSize(_ size: NSSize) {
    if size.width != frame.width {
      collectionViewLayout?.invalidateLayout()
    }
    super.setFrameSize(size)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else {
      return nil
    }
    if !selectionIndexPaths.contains(path) {
      selectionIndexPaths = [path]
    }
    return context()
  }
}

extension Hub: NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
  func numberOfSections(in grid: NSCollectionView) -> Int { page.sections.count }
  func collectionView(_ grid: NSCollectionView, numberOfItemsInSection section: Int) -> Int { page.sections[section].items.count }

  private func hasLines(_ section: Int) -> Bool {
    if case .line = page.sections[section].items.first {
      return true
    }
    return false
  }

  func collectionView(_ grid: NSCollectionView, layout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
    if page.sections[section].items.isEmpty {
      return NSEdgeInsets()
    }
    return hasLines(section) ? NSEdgeInsets(top: 0, left: 20, bottom: 8, right: 20) : NSEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
  }

  func collectionView(_ grid: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt path: IndexPath) -> NSSize {
    hasLines(path.section) ? NSSize(width: max(200, grid.bounds.width - 40), height: 38) : HubCard.size
  }

  func collectionView(_ grid: NSCollectionView, layout: NSCollectionViewLayout, minimumLineSpacingForSectionAt section: Int) -> CGFloat {
    hasLines(section) ? 0 : (layout as! NSCollectionViewFlowLayout).minimumLineSpacing
  }

  func collectionView(_ grid: NSCollectionView, layout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
    page.sections[section].header.map { NSSize(width: 1, height: $0.action == nil ? 32 : 40) } ?? .zero
  }

  func collectionView(_ grid: NSCollectionView, viewForSupplementaryElementOfKind kind: String, at path: IndexPath) -> NSView {
    let header = grid.makeSupplementaryView(ofKind: kind, withIdentifier: .header, for: path)
    fill(header as? HubHeaderView, at: path.section)
    return header
  }

  private func fill(_ header: HubHeaderView?, at index: Int) {
    guard page.sections.indices.contains(index) else {
      return
    }
    let section = page.sections[index]
    header?.show(section, isOpen: expanded.contains(section.key)) { [weak self] in
      self?.expanded.formSymmetricDifference([section.key])
      self?.refresh()
    } act: { [weak self] in
      if let silent = section.silent {
        self?.actions.forceServer(silent)
      } else {
        self?.actions.quitUnused(section.folded ?? [])
      }
    }
  }

  func collectionView(_ grid: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
    let item = grid.makeItem(withIdentifier: hasLines(path.section) ? .line : .run, for: path)
    fill(item, at: path)
    return item
  }

  private func fill(_ view: NSCollectionViewItem?, at path: IndexPath) {
    switch item(at: path) {
    case .line(let row):
      (view as? SRPageLine)?.show(row)
    case .run(let run):
      (view as? HubCard)?.show(run, among: page.among) { [weak self] in
        self?.select(runs: [run.identifier])
        self?.selectionChanged()
      } open: { [weak self] in
        self?.open(run)
      } quit: { [weak self] in
        self?.quit([run])
      }
    case nil:
      break
    }
  }

  func collectionView(_ grid: NSCollectionView, shouldSelectItemsAt paths: Set<IndexPath>) -> Set<IndexPath> {
    paths.filter { run(at: $0) != nil }
  }

  func collectionView(_ grid: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { selectionChanged() }
  func collectionView(_ grid: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { selectionChanged() }
}

// MARK: - The window

extension Hub: NSWindowDelegate, NSDraggingDestination, NSMenuItemValidation {
  func windowDidChangeOcclusionState(_ notification: Notification) {
    watch.watching = window.isVisible && window.occlusionState.contains(.visible)
  }

  func windowWillClose(_ notification: Notification) {
    watch.watching = false
    grid.selectionIndexPaths = []
    selectionChanged()
    isReady = false
    reviewsWhenReady = false
    showsWhenRead = nil
  }

  /// Its commands are in the menu bar while it is the main window.
  func windowDidBecomeMain(_ notification: Notification) {
    guard menu == nil, let bar = NSApp.mainMenu else {
      return
    }
    let commands = NSMenu(title: "Runs")
    commands.addItem(withTitle: "Open", action: #selector(openSelection), keyEquivalent: "")
    commands.addItem(withTitle: "Quit Selected Runs", action: #selector(quitSelection), keyEquivalent: "")
    commands.addItem(withTitle: "Review Unused…", action: #selector(reviewUnused), keyEquivalent: "")
    commands.addItem(.separator())
    commands.addItem(withTitle: "Find…", action: #selector(findRun), keyEquivalent: "f")
    commands.addItem(withTitle: "Show Inspector", action: #selector(toggleDetails), keyEquivalent: "i").keyEquivalentModifierMask = [.option, .command]
    for item in commands.items {
      item.target = self
    }
    let index = NSApp.windowsMenu.map(bar.indexOfItem(withSubmenu:)) ?? -1
    menu = bar.insertItem(withTitle: commands.title, action: nil, keyEquivalent: "", at: index < 0 ? bar.numberOfItems : index)
    menu?.submenu = commands
  }

  func windowDidResignMain(_ notification: Notification) {
    menu.map { $0.menu?.removeItem($0) }
    menu = nil
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(reviewUnused):
      return page.canReview
    case #selector(openSelection):
      let runs = selection
      let isEnded = runs.count == 1 && runs[0].state == .ended
      item.title = isEnded ? "Show Details" : "Open"
      return isEnded || runs.count == 1 && runs[0].canOpen
    case #selector(quitSelection):
      return SRCanQuit(selection)
    case #selector(toggleDetails):
      item.title = inspector.isCollapsed ? "Show Inspector" : "Hide Inspector"
      return true
    default:
      return true
    }
  }

  private func apps(in drag: NSDraggingInfo) -> [String] {
    let urls = drag.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    return urls.filter { $0.pathExtension == "app" }.map { $0.path(percentEncoded: false) }
  }

  func draggingEntered(_ drag: NSDraggingInfo) -> NSDragOperation {
    window.attachedSheet == nil && !apps(in: drag).isEmpty ? .copy : []
  }

  func performDragOperation(_ drag: NSDraggingInfo) -> Bool {
    let apps = apps(in: drag)
    DispatchQueue.main.async { SRInterface.shared.runFiles(apps) }
    return !apps.isEmpty
  }
}

// MARK: - The toolbar

private extension NSToolbarItem.Identifier {
  static let review = Self("review"), run = Self("run"), runNewest = Self("app"), runNewestWith = Self("with")
  static let search = Self("search"), details = Self("details")
}

extension Hub: NSToolbarDelegate, NSSearchFieldDelegate {
  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .review, .run, .search, .details]
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarDefaultItemIdentifiers(toolbar) + [.runNewest, .runNewestWith]
  }

  /// The page of an app has buttons of its own.
  private func arrangeToolbar() {
    guard let toolbar = window.toolbar else {
      return
    }
    let instead: [NSToolbarItem.Identifier: NSToolbarItem.Identifier] =
      app == nil ? [.runNewest: .review, .runNewestWith: .run] : [.review: .runNewest, .run: .runNewestWith]
    for (index, item) in toolbar.items.enumerated() {
      if let other = instead[item.itemIdentifier] {
        toolbar.removeItem(at: index)
        toolbar.insertItem(withItemIdentifier: other, at: index)
      }
    }
    for item in toolbar.items where [.runNewest, .runNewestWith].contains(item.itemIdentifier) {
      item.isEnabled = page.canRunApp
      (item.view as? NSControl)?.isEnabled = page.canRunApp
    }
  }

  func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
    switch identifier {
    case .search:
      let item = NSSearchToolbarItem(itemIdentifier: identifier)
      item.searchField.placeholderString = "Search"
      item.searchField.delegate = self
      item.preferredWidthForSearchField = 180
      item.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
      search = item
      return item
    case .review:
      return toolbarItem(identifier, review, label: "Review Unused…")
    case .run:
      return toolbarItem(identifier, button("Run App…", symbol: "play.fill", target: nil, #selector(SRInterface.runApp)))
    case .runNewest:
      return toolbarItem(identifier, button("Run", symbol: "play.fill", target: self, #selector(runNewest)))
    case .runNewestWith:
      return toolbarItem(identifier, button("Run With…", target: self, #selector(runNewestWith)))
    case .details:
      let item = NSToolbarItem(itemIdentifier: identifier)
      item.label = "Toggle Inspector"
      item.toolTip = item.label
      item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: item.label)
      item.target = self
      item.action = #selector(toggleDetails)
      return item
    default:
      return nil
    }
  }

  private func button(_ title: String, symbol: String? = nil, target: AnyObject?, _ action: Selector) -> NSButton {
    let button = NSButton(title: title, target: target, action: action)
    button.bezelStyle = .toolbar
    if let symbol {
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      button.imagePosition = .imageLeading
    }
    return button
  }

  private func toolbarItem(_ identifier: NSToolbarItem.Identifier, _ button: NSButton, label: String? = nil) -> NSToolbarItem {
    let item = NSToolbarItem(itemIdentifier: identifier)
    item.view = button
    item.label = label ?? button.title
    item.toolTip = item.label
    item.target = button.target
    item.action = button.action
    item.autovalidates = false
    return item
  }

  func controlTextDidChange(_ notification: Notification) {
    refresh()
  }
}
