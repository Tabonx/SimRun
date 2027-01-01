// The windows of MacTest that tests/checks/mac-elements.js and mac-picture.sh look at: what SwiftUI and AppKit have on a Mac. Probe opens them.
import AppKit
import SwiftUI

struct Item: Identifiable, Hashable {
  let id: String
  var size = 0
  var children: [Item]?
}

@MainActor @Observable final class Screens {
  static let shared = Screens()
  @ObservationIgnored var open: OpenWindowAction?
  @ObservationIgnored var openSettings: OpenSettingsAction?
  var row: String? = "Inbox"
  var file: Item.ID?
  var starred: Set<String> = []
  var sheet = false
  var popover = false
  var alert = false
  var spins = false
}

struct ScreensOpener: ViewModifier {
  @Environment(\.openWindow) var openWindow
  @Environment(\.openSettings) var openSettings
  func body(content: Content) -> some View {
    content.onAppear {
      Screens.shared.open = openWindow
      Screens.shared.openSettings = openSettings
    }
  }
}

// ---- a sidebar, a table, a toolbar and a search field
struct LibraryView: View {
  @Bindable var screens = Screens.shared
  @State var search = ""
  @State var layout = "List"
  let files = [Item(id: "Report", size: 12), Item(id: "Letter", size: 3), Item(id: "Photo", size: 512)]
  let folders = [Item(id: "Work", children: [Item(id: "Plans"), Item(id: "Notes")]), Item(id: "Home", children: [Item(id: "Garden")])]
  var body: some View {
    NavigationSplitView {
      List(selection: $screens.row) {
        Section("Mail") {
          Label("Inbox", systemImage: "tray").badge(3).tag("Inbox").help("Inbox")
          Label("Sent", systemImage: "paperplane").tag("Sent").help("What you wrote")
        }
        Section("Folders") {
          OutlineGroup(folders, children: \.children) { Text($0.id) }
        }
      }.navigationSplitViewColumnWidth(min: 180, ideal: 180, max: 260)
    } detail: {
      Table(files, selection: $screens.file) {
        TableColumn("Name", value: \.id)
        TableColumn("Size") { Text("\($0.size) KB").accessibilityIdentifier("size.\($0.id)") }
        TableColumn("Star") { file in
          Toggle("Star \(file.id)", isOn: Binding(get: { screens.starred.contains(file.id) }, set: { _ in screens.starred.formSymmetricDifference([file.id]) })).labelsHidden()
        }
      }
      .navigationTitle(screens.row ?? "Library")
      .searchable(text: $search, prompt: "Find a file")
      .toolbar {
        ToolbarItem { Button("Add", systemImage: "plus") {}.help("New file") }
        ToolbarItem { Button("Remove", systemImage: "minus") {}.disabled(true) }
        ToolbarItem {
          Picker("Layout", selection: $layout) { ForEach(["List", "Grid"], id: \.self) { Text($0) } }.pickerStyle(.segmented).help("How it looks")
        }
        ToolbarItem { Menu("More", systemImage: "ellipsis") { Button("Archive") {} } }
      }
    }.frame(width: 760, height: 420)
  }
}

// ---- controls, and what opens over a window
struct ControlsView: View {
  @Bindable var screens = Screens.shared
  @State var name = "Ada"
  @State var secret = "abc"
  @State var text = "Two\nlines"
  @State var gift = true
  @State var express = false
  @State var flavor = "Plum"
  @State var size = "M"
  @State var volume = 40.0
  @State var count = 2
  @State var more = true
  let flavors = ["Plum", "Fig"]
  var body: some View {
    VStack(alignment: .leading) {
      Text("Order").font(.title).accessibilityAddTraits(.isHeader)
      Form {
        TextField("Name", text: $name, prompt: Text("Your name")).accessibilityIdentifier("name")
        TextField("Note", text: .constant(""), prompt: Text("Optional"))
        SecureField("Password", text: $secret)
        Toggle("Gift", isOn: $gift)
        Toggle("Express", isOn: $express).toggleStyle(.switch)
        Picker("Flavor", selection: $flavor) { ForEach(flavors, id: \.self) { Text($0) } }
        Picker("Size", selection: $size) { ForEach(["S", "M"], id: \.self) { Text($0) } }.pickerStyle(.radioGroup)
        Slider(value: $volume, in: 0...100) { Text("Volume") }
        Stepper("Count: \(count)", value: $count)
        LabeledContent("Total", value: "12 €")
      }
      TextEditor(text: $text).frame(height: 40).accessibilityLabel("Message")
      DisclosureGroup("Details", isExpanded: $more) { Text("Ships on Monday") }
      Link("Terms", destination: URL(string: "https://example.com")!)
      Image(systemName: "star.fill").accessibilityLabel("Favorite")
      Image(systemName: "circle").accessibilityHidden(true)
      ProgressView(value: 0.25) { Text("Upload") }
      HStack {
        Button("Sheet") { screens.sheet = true }.help("Sheet")
        Button("Popover") { screens.popover = true }.popover(isPresented: $screens.popover) {
          VStack {
            Text("In the popover")
            Button("Fine") { screens.popover = false }
          }.padding()
        }
        Button("Alert") { screens.alert = true }
        Button("Buy") {}.disabled(true).keyboardShortcut(.defaultAction)
        if screens.spins { ProgressView().controlSize(.small) }
      }
      ScrollView {
        VStack { ForEach(1..<6) { number in Button("Offer \(number)") { Did.shared.last = "offer \(number)" } } }
      }.frame(height: 50)
    }
    .padding().frame(width: 420)
    .sheet(isPresented: $screens.sheet) {
      VStack {
        Text("Really?")
        Button("Done") { screens.sheet = false }.keyboardShortcut(.defaultAction)
      }.padding(40)
    }
    .alert("Delete the order?", isPresented: $screens.alert) {
      Button("Delete", role: .destructive) {}
      Button("Cancel", role: .cancel) {}
    } message: { Text("It can't be undone.") }
  }
}

// ---- values that aren't text, and texts with a common title
struct ValuesView: View {
  @State var people = 1_234_567
  @State var due = Calendar.current.date(from: DateComponents(year: 2026, month: 5, day: 4, hour: 9, minute: 30))!
  @State var tint = Color.red
  var body: some View {
    Form {
      Stepper("People", value: $people)
      DatePicker("Due", selection: $due)
      DatePicker("Far away", selection: .constant(Date(timeIntervalSince1970: 0))).environment(\.timeZone, TimeZone(secondsFromGMT: 14 * 3600)!)
      DatePicker("Day", selection: $due, displayedComponents: .date)
      ColorPicker("Tint", selection: $tint)
      LabeledContent("Folder") {
        Button("Show") {}
        Button("Change") {}
      }
      LabeledContent("1", value: "102 points")
      SecureField("Code", text: .constant(""), prompt: Text("Required"))
      Menu("Merge") { Button("Squash") {} } primaryAction: {}
      LabeledContent("Save as") { Menu("PDF") { Button("Text") {} } primaryAction: {} }
      Button("OK") {}.accessibilityLabel("Accept")
      Button("Bread") {}.accessibilityValue("Rye")
      LabeledContent("Rating") { Image(systemName: "star.fill").accessibilityLabel("Favorite") }
      LabeledContent("Size") {
        Text("4 KB")
        Text("on disk")
      }
      LabeledContent("Comment") { TextField("Optional", text: .constant("")) }
      GroupBox("Address") {
        Text("Main Street")
        Text("Springfield")
      }
    }.padding().frame(width: 400)
  }
}

// The same buttons in each row of a list that is longer than its window. Some rows say the same, and two say nothing
struct RowsView: View {
  @State var filter = ""
  @State var left = Dictionary(uniqueKeysWithValues: (10..<60).map { ($0, 2) })
  var body: some View {
    TextField("Filter", text: $filter)
    List(left.keys.sorted().filter { filter.isEmpty || "\($0)" == filter }, id: \.self) { n in
      if n == 18 || n == 19 {
        Text("Part").accessibilityAddTraits(.isHeader).accessibilityIdentifier("part")
      } else {
        HStack {
          switch n {
          case 13, 14: Text("Twin")
          case 17, 57: Text("Far")
          case 15, 16: TextField("Label", text: .constant(""))
          default: Text("Jar \(n): \(left[n]!)")
          }
          Button("Use") { left[n]! -= 1 }.accessibilityIdentifier("use")
          ControlGroup { Button("Add") { left[n]! += 1 } }.fixedSize()
        }
      }
    }.frame(width: 300, height: 300)
  }
}

// Two lists with the same rows, until the first one of the left list goes
struct PairView: View {
  @State var left = [1, 2, 3]
  @State var used = ""
  var body: some View {
    Text(used).accessibilityIdentifier("used")
    Button("Shorten") { left.removeFirst() }
    HStack {
      ForEach(["left", "right"], id: \.self) { side in
        List(side == "left" ? left : [1, 2, 3], id: \.self) { n in
          Text("Row")
          ControlGroup { Button("Add") { used += " \(side) \(n)" } }.fixedSize()
        }
      }
    }.frame(width: 400, height: 200)
  }
}

// ---- Liquid Glass over a pattern of which a picture shows whether it was really sampled
struct GlassView: View {
  var body: some View {
    HStack(spacing: 0) { ForEach(0..<16) { Rectangle().fill($0 % 2 == 0 ? Color.red : Color.blue).frame(width: 25) } }
      .frame(width: 400, height: 200)
      .overlay {
        if #available(macOS 26, *) {
          Text("Glass").font(.title).frame(width: 240, height: 100).glassEffect(.regular, in: .rect(cornerRadius: 20))
        }
      }
  }
}

// ---- texts of colors and fonts that a check knows
struct ColorsView: View {
  var body: some View {
    VStack(spacing: 0) {
      Group {
        Text("Plain").font(.system(size: 19, weight: .bold))
        Text("Faded").opacity(0.5)
        Text("Rounded").fontDesign(.rounded)
        Text("\(Text("Two").foregroundStyle(.black)) colors")
        Text("Less \(Text("opaque").foregroundStyle(.secondary))")
      }
      .foregroundStyle(Color(.sRGB, red: 0.8, green: 0, blue: 0)).frame(width: 200, height: 40).background(.white)
      Text("Striped").foregroundStyle(.black).frame(width: 200, height: 40)
        .background { HStack(spacing: 0) { ForEach(0..<50) { ($0 % 2 == 0 ? Color.red : Color.blue).frame(width: 4) } } }
      Text("Covered").foregroundStyle(.black).frame(width: 200, height: 40).background(.white).overlay { Color.green }
      Image(nsImage: NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in   // a badge with its text in one picture
        NSColor.blue.setFill()
        NSBezierPath(ovalIn: rect).fill()
        "1".draw(at: NSPoint(x: 8, y: 4), withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 14)])
        return true
      }).accessibilityLabel("Badge").frame(width: 200, height: 40)
      Button("Pay") {}.buttonStyle(.plain).foregroundStyle(.white).frame(width: 200, height: 40).background(Color(.sRGB, red: 0, green: 0, blue: 0.6))
    }.font(.system(size: 15))
  }
}

struct SettingsView: View {
  @AppStorage("flag") var flag = false
  var body: some View {
    TabView {
      Toggle("Flag", isOn: $flag).padding().frame(width: 360, height: 90).tabItem { Label("General", systemImage: "gear") }
      Text("Nothing here").padding().frame(width: 360, height: 90).tabItem { Label("Advanced", systemImage: "star") }
    }
  }
}

struct ScreenCommands: Commands {
  var body: some Commands {
    CommandMenu("Order") {
      Button("Send") {}.keyboardShortcut("s", modifiers: [.command, .shift])
      Button("Take Back") {}.disabled(true)
      Toggle("Urgent", isOn: .constant(true))
      Menu("Sort By") {
        Button("Name") {}
        Button("Price") {}.keyboardShortcut(.upArrow, modifiers: .option)
      }
    }
  }
}

// ---- AppKit alone
final class Drawn: NSView {   // tells accessibility only of two dots, which look the same
  static weak var last: Drawn?
  lazy var dots = [0, 10].map { x in
    let dot = NSAccessibilityElement()
    dot.setAccessibilityParent(self)
    dot.setAccessibilityRole(.button)
    dot.setAccessibilityLabel("Dot")
    dot.setAccessibilityFrameInParentSpace(NSRect(x: x, y: 0, width: 10, height: 10))
    return dot
  }
  override func draw(_ dirty: NSRect) {
    NSColor.systemGreen.setFill()
    bounds.fill()
  }
  override var intrinsicContentSize: NSSize { NSSize(width: 40, height: 20) }
  override func accessibilityChildren() -> [Any]? { dots }
}

final class Outline: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
  static let shared = Outline()
  static weak var view: NSOutlineView?
  let tree: [String: [String]] = ["": ["Fruit", "Bread"], "Fruit": ["Apple", "Pear"], "Bread": (1...50).map { "Roll \($0)" }]
  func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { tree[item as? String ?? ""]?.count ?? 0 }
  func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { tree[item as? String ?? ""]![index] }
  func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { tree[item as! String] != nil }
  func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
    let cell = NSTableCellView(), text = NSTextField(labelWithString: item as! String)
    text.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(text)
    cell.textField = text
    NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: cell.leadingAnchor), text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
    return cell
  }
}

// A table and an outline of AppKit's with the same rows, each with a button that counts down in its text, and an old table of cells
final class Boxes: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate {
  static let shared = Boxes()
  let table = NSTableView(), outline = NSOutlineView(), cells = NSTableView()
  var shown: [NSDictionary] = []
  func show(_ names: [String]) {
    shown = names.map { ["name": $0, "id": UUID()] }
    table.reloadData()
    outline.reloadData()
    cells.reloadData()
  }
  func row(_ item: Any) -> NSView {
    let name = (item as! NSDictionary)["name"] as! String
    let row = NSStackView(views: [NSTextField(labelWithString: "\(name): 2"), NSButton(title: "Use", target: self, action: #selector(use))])
    return row
  }
  @objc func use(_ button: NSButton) {
    let label = button.superview!.subviews[0] as! NSTextField, parts = label.stringValue.split(separator: " ")
    label.stringValue = "\(parts[0]) \(Int(parts[1])! - 1)"
  }
  func numberOfRows(in tableView: NSTableView) -> Int { shown.count }
  func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? { self.row(shown[row]) }
  func tableView(_ tableView: NSTableView, objectValueFor column: NSTableColumn?, row: Int) -> Any? { shown[row]["name"] }
  func outlineView(_ outline: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? shown.count : 0 }
  func outlineView(_ outline: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { shown[index] }
  func outlineView(_ outline: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
  func outlineView(_ outline: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? { row(item) }
}

// Lists of AppKit's without rows: one that uses its items again, and one whose elements are made anew for each look
final class Tiles: NSObject, NSCollectionViewDataSource, NSBrowserDelegate {
  final class Tile: NSCollectionViewItem {
    override func loadView() {
      let inner = NSStackView(views: [NSButton(title: "Listed", target: self, action: #selector(use))])
      inner.setAccessibilityElement(true)
      inner.setAccessibilityRole(.list)
      view = NSStackView(views: [NSButton(title: "Use", target: self, action: #selector(use)),
                                 NSSegmentedControl(labels: ["Plus"], trackingMode: .momentary, target: self, action: #selector(use)), inner])
    }
    @objc func use() { Tiles.used.append(" \(title!)") }
  }
  static let shared = Tiles()
  static var used = ""
  func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { 60 }
  func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
    let tile = view.makeItem(withIdentifier: .init("tile"), for: path)
    tile.title = "\(path.item)"
    return tile
  }
  func browser(_ browser: NSBrowser, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? 3 : 0 }
  func browser(_ browser: NSBrowser, child index: Int, ofItem item: Any?) -> Any { "File \(index)" }
  func browser(_ browser: NSBrowser, isLeafItem item: Any?) -> Bool { item != nil }
  func browser(_ browser: NSBrowser, objectValueForItem item: Any?) -> Any? { item }
  @objc func pick(_ browser: NSBrowser) { Tiles.used.append(" file \(browser.selectedRow(inColumn: 0))") }
}

extension Probe {
  @objc static func tilesUsed() -> String { Tiles.used }
  @objc static func scrollTiles(_ x: Double) {
    let all = NSApp.windows.first { $0.title == "Tiles" }!.contentView!
    func scrolls(_ view: NSView) -> [NSScrollView] { view.subviews.flatMap { [$0 as? NSScrollView].compactMap { $0 } + scrolls($0) } }
    let inner = scrolls(all).last { $0.enclosingScrollView?.documentView is NSCollectionView }!
    inner.contentView.scroll(to: NSPoint(x: x, y: 0))
    inner.reflectScrolledClipView(inner.contentView)
  }
  // in a grid, or in a section that scrolls to the side
  @objc static func tiles(_ aside: Bool) {
    let w = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 300, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.title = "Tiles"
    let tiles = NSCollectionView(), grid = NSCollectionViewFlowLayout(), scroll = NSScrollView(frame: NSRect(x: 0, y: 150, width: 300, height: 150))
    grid.itemSize = NSSize(width: 280, height: 30)
    let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
    let size = NSCollectionLayoutSize(widthDimension: .absolute(200), heightDimension: .absolute(30))
    let section = NSCollectionLayoutSection(group: .horizontal(layoutSize: size, subitems: [item]))
    section.orthogonalScrollingBehavior = .continuous
    tiles.collectionViewLayout = aside ? NSCollectionViewCompositionalLayout(section: section) : grid
    tiles.register(Tiles.Tile.self, forItemWithIdentifier: .init("tile"))
    tiles.dataSource = Tiles.shared
    scroll.documentView = tiles
    let browser = NSBrowser(frame: NSRect(x: 0, y: 0, width: 300, height: 150))
    browser.delegate = Tiles.shared
    browser.target = Tiles.shared
    browser.action = #selector(Tiles.pick)
    w.contentView!.addSubview(scroll)
    w.contentView!.addSubview(browser)
    browser.loadColumnZero()
    w.makeKeyAndOrderFront(nil)
  }
  @objc static func boxes(_ names: [String]) {
    let boxes = Boxes.shared
    if boxes.table.window == nil {
      let w = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 300, height: 450), styleMask: [.titled, .closable], backing: .buffered, defer: false)
      w.isReleasedWhenClosed = false
      w.title = "Boxes"
      let views = [boxes.table, boxes.outline, boxes.cells].enumerated().map { i, table in
        table.addTableColumn(NSTableColumn(identifier: .init("name")))
        table.rowHeight = 28
        table.dataSource = boxes
        table.delegate = table == boxes.cells ? nil : boxes
        let scroll = NSScrollView(frame: NSRect(x: 0, y: i * 150, width: 300, height: 150))
        scroll.documentView = table
        return scroll
      }
      views.forEach(w.contentView!.addSubview)
      w.makeKeyAndOrderFront(nil)
    }
    boxes.show(names)
  }
  @objc static func openWindow(_ id: String) {
    Screens.shared.open!(id: id)
  }
  // A button "Twin" in the window with the title, a new one each time, or none
  @objc static func twin(_ shown: Bool, in title: String) {
    let view = NSApp.windows.first { $0.title == title && $0.isVisible }!.contentView!
    view.subviews.filter { ($0 as? NSButton)?.title == "Twin" }.forEach { $0.removeFromSuperview() }
    if shown {
      let button = NSButton(title: "Twin", target: nil, action: nil)
      button.frame = NSRect(x: 0, y: 0, width: 80, height: 24)
      view.addSubview(button)
    }
  }
  @objc static func openSettings() {
    Screens.shared.openSettings!()
  }
  @objc static func show(_ what: String, _ shown: Bool) {
    switch what {
    case "sheet": Screens.shared.sheet = shown
    case "popover": Screens.shared.popover = shown
    case "alert": Screens.shared.alert = shown
    default: Screens.shared.spins = shown
    }
  }
  @objc static func appearance(_ name: String) {
    NSApp.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
  }
  @objc static func appKit() {
    let w = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 420, height: 420), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.title = "AppKit"
    let name = NSTextField(string: "Ada"), search = NSSearchField(), combo = NSComboBox(), pop = NSPopUpButton(), segments = NSSegmentedControl(labels: ["Day", "Week"], trackingMode: .selectOne, target: nil, action: nil)
    name.identifier = .init("appkit.name")
    search.placeholderString = "Search"
    combo.addItems(withObjectValues: ["One", "Two"])
    combo.stringValue = "One"
    pop.addItems(withTitles: ["Red", "Green"])
    pop.identifier = .init("appkit.color")
    segments.selectedSegment = 1
    let check = NSButton(checkboxWithTitle: "Loud", target: nil, action: nil), radio = NSButton(radioButtonWithTitle: "Left", target: nil, action: nil)
    check.allowsMixedState = true
    check.toolTip = "Hard to miss"
    check.state = .mixed
    radio.state = .on
    let slider = NSSlider(value: 0.3, minValue: 0, maxValue: 1, target: nil, action: nil), push = NSButton(title: "Go", image: NSImage(systemSymbolName: "trash", accessibilityDescription: nil)!, target: nil, action: nil)
    push.isEnabled = false
    slider.toolTip = "Warmth"
    let drawn = Drawn()
    Drawn.last = drawn
    let tabs = NSTabView()
    for title in ["First", "Second"] {
      let tab = NSTabViewItem(identifier: title)
      tab.label = title
      tab.view = NSTextField(labelWithString: "In \(title)")
      tabs.addTabViewItem(tab)
    }
    let outline = NSOutlineView(), column = NSTableColumn(identifier: .init("name")), scroll = NSScrollView()
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.dataSource = Outline.shared
    outline.delegate = Outline.shared
    scroll.documentView = outline
    outline.reloadData()
    outline.expandItem("Fruit")
    outline.selectRowIndexes([1], byExtendingSelection: false)
    Outline.view = outline
    let label = NSTextField(labelWithString: "Name:")
    label.identifier = .init("_NS:1")   // as in a nib
    label.setAccessibilityServesAsTitleForUIElements([name])
    name.setAccessibilityTitleUIElement(label)
    let grid = NSGridView(views: [[label, name], [NSTextField(labelWithString: "Color:"), pop], [search, combo], [segments, slider], [check, radio], [push, drawn], [tabs, scroll]])
    for view in [tabs, scroll] as [NSView] {
      view.heightAnchor.constraint(equalToConstant: 100).isActive = true
      view.widthAnchor.constraint(equalToConstant: 190).isActive = true
    }
    w.contentView = grid
    w.setContentSize(grid.fittingSize)
    w.makeKeyAndOrderFront(nil)
    kept.append(w)
  }
  @objc static func swapDots() {
    Drawn.last!.dots.reverse()
  }
  @objc static func expandAll() {
    Outline.view!.expandItem(nil, expandChildren: true)
  }
  // From the run loop, as a click does: a menu holds up what opened it.
  @objc static func openMenu(_ open: Bool) {
    let pop = NSApp.windows.first { $0.title == "AppKit" && $0.isVisible }!.contentView!.subviews.lazy.compactMap { $0 as? NSPopUpButton }.first!
    RunLoop.main.perform(inModes: [.common]) { open ? pop.performClick(nil) : pop.menu!.cancelTracking() }
  }
  // "minimize", "close", "hide" (the app), "unhide"
  @objc static func putAway(_ title: String, _ how: String) {
    let window = NSApp.windows.first { $0.title == title && $0.isVisible }
    switch how {
    case "minimize": window!.miniaturize(nil)
    case "close": window!.close()
    case "hide": NSApp.hide(nil)
    default: NSApp.unhide(nil)
    }
  }
}

// Mistakes that app.audit() finds in SwiftUI and AppKit, and beside each what only looks like one.
extension Probe {
  @objc static func audit() {
    let w = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 400, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.title = "Audit"
    w.appearance = NSAppearance(named: .aqua)
    let swiftUI = NSHostingView(rootView: AuditView())
    swiftUI.frame = NSRect(x: 0, y: 80, width: 400, height: 220)
    let faint = NSTextField(labelWithString: "Faint label"), cut = NSButton(title: "Send a reminder", target: nil, action: nil)
    let nameless = NSButton(title: "", target: nil, action: nil), gray = NSTextField(labelWithString: "Gray label")
    faint.textColor = .systemYellow
    gray.textColor = .secondaryLabelColor
    cut.cell!.lineBreakMode = .byTruncatingTail
    for (i, view) in [faint, gray, cut, nameless].enumerated() {
      view.frame = NSRect(x: 16 + i * 90, y: 30, width: 80, height: 24)
      w.contentView!.addSubview(view)
    }
    w.contentView!.addSubview(swiftUI)
    w.makeKeyAndOrderFront(nil)
  }
}

struct AuditView: View {
  @State private var text = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Button {} label: { Circle().fill(.blue).frame(width: 30, height: 30) }.buttonStyle(.plain)
        Button {} label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Close")
        TextField("Placeholder", text: $text)
      }
      HStack {
        Text("Paid yesterday").foregroundStyle(.yellow)
        Text("Due in a week").foregroundStyle(.secondary)
        Button("Disabled") {}.disabled(true)
      }
      HStack {
        Button("Archive all of them") {}.lineLimit(1).frame(width: 90)
        Button("Loading…") {}
        Text("The title of a film").lineLimit(1).frame(width: 70)
        Menu("Merge") { Button("Squash") {} } primaryAction: {}
      }
    }
    .padding()
  }
}
