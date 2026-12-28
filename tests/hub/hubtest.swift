// The window with all runs, never on the screen: its keys, menus, search and selection, and the records it reads.
import AppKit

nonisolated final class SampleWatch: SRWatch {
  nonisolated(unsafe) var sample: [SRThings] = []
  nonisolated(unsafe) var opened: [String] = []
  nonisolated(unsafe) var rechecked: [String] = []

  override var groups: [SRThings] { sample }
  override var ready: Bool { true }
  override func open(_ run: SRThing) { opened.append(run.identifier) }
  override func recheck(_ runs: [SRThing], then: @escaping () -> Void) { rechecked = runs.map(\.identifier) }
}

private func wait(_ what: String, until done: () -> Bool) {
  let limit = Date(timeIntervalSinceNow: 20)
  while !done() {
    expect(limit > .now, true, "waited for \(what)")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
  }
}

private func loadedHub(_ watch: SampleWatch) -> Hub {
  let hub = Hub(watch: watch)
  let crash: [String: Any] = ["launchID": "crash", "title": "Crash", "started": Date.now, "ended": Date.now, "crashed": true]
  for folder in hub.history.folders {
    try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    expect(NSDictionary(dictionary: crash).write(toFile: folder + "/crash.plist", atomically: true), true)
  }
  hub.history.update([])
  hub.apps.lookBeside(hub.history.folders)
  wait("the ended runs and the builds") { hub.history.ended != nil && hub.apps.all != nil }
  hub.refresh()
  return hub
}

private func key(_ character: Int) -> NSEvent {
  let text = String(UnicodeScalar(character)!)
  return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                          characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)!
}

func testWindow() {
  NSApplication.shared.setActivationPolicy(.prohibited)
  let watch = SampleWatch()
  let runs = server("a", runs: [run("One", in: "x"), run("Two", in: "x"), run("Three", in: "y"), run("Left", in: "z", unused: true)])
  watch.sample = [runs]
  let hub = loadedHub(watch)
  let selected = { Set(hub.selection.map(\.name)) }

  let checkout = runs.all[0].checkoutKey
  hub.select(page: checkout)
  expect(selected(), [], "another page starts without a selection")
  hub.grid.selectAll(nil)
  expect(selected(), ["One", "Two"], "Select All stays in the checkout")
  hub.grid.keyDown(with: key(NSCarriageReturnCharacter))
  expect(watch.opened, [], "Return opens one run only")
  hub.grid.keyDown(with: key(NSDeleteCharacter))
  expect(watch.rechecked.count, 2, "Delete quits all of them")

  watch.sample = [server("b", runs: [run("One", in: "x")])]
  hub.refresh()
  expect(selected(), [], "a relaunch doesn't take over the selection")
  watch.sample = [runs]
  hub.select(page: HubPage.allRuns)

  hub.search?.searchField.stringValue = "two"
  hub.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
  hub.grid.selectAll(nil)
  expect(selected(), ["Two"], "the search")
  hub.grid.keyDown(with: key(NSCarriageReturnCharacter))
  expect(watch.opened, [runs.all[1].identifier])
  expect(hub.contextMenu().items.map(\.title), ["Open", "Quit…"])
  hub.search?.searchField.stringValue = ""
  hub.refresh()
  expect(selected(), ["Two"], "the selection stays when the search ends")
  hub.grid.selectAll(nil)
  expect(hub.contextMenu().items.map(\.title), ["Quit…"], "several runs")

  let fold = hub.page.sections.firstIndex { $0.folded != nil }!
  hub.window.layoutIfNeeded()
  let header = hub.grid.supplementaryView(forElementKind: NSCollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: fold)) as? HubHeaderView
  expect(header != nil, true, "the header of a folded checkout")
  header?.disclosure.performClick(nil)
  hub.grid.selectAll(nil)
  expect(selected(), ["One", "Two", "Three", "Left"], "an open checkout can be selected")
  header?.disclosure.performClick(nil)
  expect(selected(), ["One", "Two", "Three"], "a folded one can't")

  testRefreshUnderTheHand(hub, watch)
  testChangedRun(hub, watch)
  testCrashDetails(hub)
  expect(hub.window.isVisible || watch.watching, false, "it must stay offscreen")
}

private func drawn(_ view: NSView) -> Data {
  RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
  view.layoutSubtreeIfNeeded()
  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
  view.cacheDisplay(in: view.bounds, to: bitmap)
  return bitmap.tiffRepresentation!
}

/// SRWatch changes a run in place.
private func testChangedRun(_ hub: Hub, _ watch: SampleWatch) {
  let details: [String: Any] = ["pid": Int(getpid()), "launchID": "a", "title": "One", "ready": false, "started": Date.now, "lastUsed": Date.now]
  let group = server("c", runs: [details])
  watch.sample = [group]
  hub.select(page: HubPage.allRuns)
  hub.grid.selectAll(nil)
  let card = hub.grid.item(at: IndexPath(item: 0, section: 0))!.view
  let picture = drawn(card), before = HubDetails(hub.selection, showsServer: false)
  expect(drawn(card) == picture, true, "nothing has changed")

  SRWatch().take(SRLook.now(), apps: [details.merging(["ready": true, "suspended": true]) { $1 }], of: group)
  hub.refresh()
  expect(drawn(card) == picture, false, "the card shows the new state")
  let after = HubDetails(hub.selection, showsServer: false)
  expect([before, after].map(\.status?.text), ["Starting…", "In background"])
  expect([before, after].map(\.canOpen), [false, true])
}

/// Runs start, end and change places while a menu is open and a search is being typed.
private func testRefreshUnderTheHand(_ hub: Hub, _ watch: SampleWatch) {
  let details = (0..<60).map { run("App \($0)", in: "x") }
  let group = server("many", runs: details)
  watch.sample = [group]
  hub.select(page: HubPage.allRuns)
  let field = hub.search!.searchField
  field.stringValue = "app"
  hub.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
  hub.window.layoutIfNeeded()
  let row = hub.page.sections[0].items.count / 2
  hub.grid.selectionIndexPaths = [IndexPath(item: row, section: 0)]
  let clicked = hub.selection[0].identifier
  hub.grid.scroll(NSPoint(x: 0, y: 400))
  let offset = hub.grid.visibleRect.minY
  expect(offset > 0, true, "it can scroll")
  expect(hub.window.makeFirstResponder(field), true)
  field.currentEditor()?.selectedRange = NSRange(location: 1, length: 1)
  let menu = hub.contextMenu()

  watch.sample = [server("new", runs: [run("App", in: "a"), run("App 0", in: "b")]), group]
  hub.refresh()
  expect(hub.grid.selectionIndexPaths == [IndexPath(item: row, section: 0)], false, "the run has moved")
  expect(hub.selection.map(\.identifier), [clicked], "the selection")
  expect(hub.grid.visibleRect.minY, offset, "the scroll position")
  expect(field.stringValue, "app", "the search")
  expect(field.currentEditor()?.selectedRange, NSRange(location: 1, length: 1), "the cursor in the search")

  hub.grid.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
  watch.opened = []
  watch.rechecked = []
  menu.performActionForItem(at: 0)
  menu.performActionForItem(at: 1)
  expect([watch.opened, watch.rechecked], [[clicked], [clicked]], "the menu acts on the run it was opened for")
  field.stringValue = ""
  hub.refresh()
}

private func testCrashDetails(_ hub: Hub) {
  var seen: [String] = []
  let observer = NotificationCenter.default.addObserver(forName: Hub.showedCrash, object: nil, queue: nil) { note in
    let launchID = note.object as! String
    MainActor.assumeIsolated { seen.append(launchID) }
  }
  hub.select(page: HubPage.ended)
  let paths = hub.page.sections[0].items.indices.map { IndexPath(item: $0, section: 0) }
  hub.grid.selectionIndexPaths = [paths[0]]
  hub.collectionView(hub.grid, didSelectItemsAt: [paths[0]])
  expect(seen, [], "nobody saw the crash without the inspector")
  hub.grid.keyDown(with: key(NSCarriageReturnCharacter))
  expect(hub.inspector.isCollapsed, false, "Return shows the details of an ended run")
  expect(seen.first, "crash")

  hub.toggleDetails(nil)
  hub.select(page: HubPage.ended)
  hub.showsWhenRead = "crash"
  hub.refresh()
  expect(hub.selection.map(\.identifier), ["crash"], "the run of a notification")
  expect(hub.inspector.isCollapsed, false)
  NotificationCenter.default.removeObserver(observer)
}

/// Of the records that tests/checks/hub.sh writes.
func testHistory() async {
  let history = RunHistory()
  history.update([])
  while history.ended == nil {
    try? await Task.sleep(for: .milliseconds(10))
  }
  let ended = history.ended!
  expect(ended.count, 50)
  expect([ended[0], ended[1], ended[2], ended[49]].map(\.identifier), ["run3", "run4", "run52", "run5"], "the newest 50, crashes first")
  let lost = ended[1]
  expect(lost.info["ended"] == nil, true, "a server that disappeared recorded no end")
  expect(lost.info["crashed"] as? Bool, false)
  let facts = Dictionary(uniqueKeysWithValues: lost.facts(showsServer: false).map { ($0.name, $0.value) })
  expect(facts["Reason"], "Ended with its server")
  expect(facts["Ended"], nil)

  let byID = Dictionary(uniqueKeysWithValues: ended.map { ($0.identifier, $0) })
  for id in ["run6", "run9"] {
    expect(byID[id]!.whyNoLog, "The log now belongs to a newer run.", id)
  }
  for (id, tail) in ["run4": "řádek\nlast", "run5": "řádek\nlast!", "run7": "bad ÿ\nlast", "run8": String(repeating: "č", count: 4095) + "!"] {
    expect(await lastLogLines(byID[id]!.readableLog!), tail, id)
  }
}
