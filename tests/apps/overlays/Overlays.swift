import SwiftUI
import UIKit
import WebKit

// Everything that can be on top of a page, each opened by a button (tests/scripts/overlays.js), and elements whose tap
// isn't where it seems: merged into a card, covered by another view.
@main
struct OverlaysApp: App {
  var body: some Scene {
    WindowGroup { HomePage() }
  }
}

struct HomePage: View {
  @State private var status = "Nothing chosen"
  @State private var alert = false
  @State private var dialog = false
  @State private var sheet: Detent?
  @State private var cover = false
  @State private var popover = false
  @State private var stacked = false
  @State private var bareWindow: UIWindow?

  enum Detent: String, Identifiable {
    case large = "Large sheet", medium = "Medium sheet", interactive = "Interactive sheet"
    var id: String { rawValue }
  }

  var body: some View {
    NavigationStack {
      List {
        Text(status).accessibilityIdentifier("status")
        Button("Alert") { alert = true }
        Button("Dialog") { dialog = true }
        Button("UIKit alert") { present(.alert) }
        Button("UIKit action sheet") { present(.actionSheet) }
        Button("Large sheet") { sheet = .large }
        Button("Medium sheet") { sheet = .medium }
        Button("Interactive sheet") { sheet = .interactive }
        Button("Stacked sheets") { stacked = true }
        Button("Full screen cover") { cover = true }
        Button("Popover") { popover = true }
          .popover(isPresented: $popover) {
            VStack {
              Text("Popover text")
              Button("Popover button") { choose("popover") }
            }
            .padding()
            .presentationCompactAdaptation(.popover)
          }
        Menu("Menu") {
          Button("Copy", systemImage: "doc.on.doc") { status = "menu: copy" }
          Button("Delete", systemImage: "trash", role: .destructive) { status = "menu: delete" }
          Menu("More") {
            Button("Nested") { status = "menu: nested" }
          }
        }
        Text("Hold me")
          .contextMenu {
            Button("Pin") { status = "context: pin" }
            Button("Mute") { status = "context: mute" }
          }
        NavigationLink("Taps") { TapsPage() }
        NavigationLink("Search") { SearchPage() }
        NavigationLink("Nested") { NestedPage(level: 1) }
        NavigationLink("Web") { WebPage() }
        NavigationLink("Bar") { BarPage() }
        NavigationLink("Pinned") { PinnedPage() }
        NavigationLink("Clipped") { ClippedPage() }
        NavigationLink("Banner") { BannerPage() }
        NavigationLink("Panel") { PanelPage() }
        NavigationLink("Loading") { LoadingPage() }
        NavigationLink("Links") { LinksPage() }
        NavigationLink("Drag") { DragPage() }
        NavigationLink("Cards") { CardsPage() }
        NavigationLink("Audit") { AuditPage().navigationTitle("Audit").navigationBarTitleDisplayMode(.inline) }
        NavigationLink("Actions") { ActionsPage() }
        NavigationLink("Moving") { MovingPage().navigationTitle("Moving").navigationBarTitleDisplayMode(.inline) }
        NavigationLink("Speed") { SpeedPage().navigationTitle("Speed").navigationBarTitleDisplayMode(.inline) }
        NavigationLink("Surfaces") { SurfacesPage().ignoresSafeArea().navigationTitle("Surfaces").navigationBarTitleDisplayMode(.inline) }
        NavigationLink("Search bar") { SearchBarPage() }
      }
      .navigationTitle("Overlays")
      .toolbar { Button("Bare window") { showBareWindow() } }
    }
    .alert("Remove it?", isPresented: $alert) {
      Button("Remove", role: .destructive) { status = "alert: remove" }
      Button("Cancel", role: .cancel) { status = "alert: cancel" }
    } message: {
      Text("This can't be undone.")
    }
    .confirmationDialog("Sort by", isPresented: $dialog, titleVisibility: .visible) {
      Button("Name") { status = "dialog: name" }
      Button("Date") { status = "dialog: date" }
    }
    .sheet(item: $sheet) { SheetPage(detent: $0) { choose($0) } }
    .sheet(isPresented: $stacked) { StackedPage() }
    .fullScreenCover(isPresented: $cover) {
      VStack {
        Text("Cover text")
        Button("Close cover") { choose("cover") }
      }
    }
  }

  private func choose(_ what: String) {
    status = "closed: \(what)"
    sheet = nil
    cover = false
    popover = false
  }

  // A window without a root view controller that lets touches through, as debug overlays have.
  private func showBareWindow() {
    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
      return
    }
    let window = UIWindow(windowScene: scene)
    window.windowLevel = .statusBar
    window.isUserInteractionEnabled = false
    window.isHidden = false
    bareWindow = window
    status = "bare window"
  }

  private func present(_ style: UIAlertController.Style) {
    let a = UIAlertController(title: "UIKit title", message: "UIKit message", preferredStyle: style)
    a.addAction(UIAlertAction(title: "Go", style: .default) { _ in status = "uikit: go" })
    a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in status = "uikit: cancel" })
    let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
    scene?.keyWindow?.rootViewController?.present(a, animated: true)
  }
}

struct SheetPage: View {
  let detent: HomePage.Detent
  let close: (String) -> Void

  var body: some View {
    NavigationStack {
      VStack {
        Text("Sheet text")
        Button("Close sheet") { close("sheet") }
      }
      .navigationTitle(detent.rawValue)
      .navigationBarTitleDisplayMode(.inline)
    }
    .presentationDetents(detent == .large ? [.large] : [.medium])
    .presentationBackgroundInteraction(detent == .interactive ? .enabled : .automatic)
  }
}

struct StackedPage: View {
  @State private var second = false
  @State private var alert = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack {
      Text("First sheet")
      Button("Second sheet") { second = true }
      Button("Close first") { dismiss() }
    }
    .sheet(isPresented: $second) {
      VStack {
        Text("Second sheet text")
        Button("Alert on top") { alert = true }
        Button("Close second") { second = false }
      }
      .alert("On top", isPresented: $alert) { Button("OK") {} }
    }
  }
}

struct NestedPage: View {
  let level: Int
  var body: some View {
    List {
      Text("Level \(level)")
      if level < 3 {
        NavigationLink("Deeper") { NestedPage(level: level + 1) }
      }
    }
    .navigationTitle("Level \(level)")
  }
}

// Rows of buttons, some of them below the floating tab bar.
struct BarPage: View {
  @State private var last = "none"
  var body: some View {
    TabView {
      ScrollView {
        VStack(spacing: 0) {
          ForEach(1..<41) { n in
            Button { last = "row \(n)" } label: { Text("Row \(n)").frame(width: 60, height: 30).contentShape(Rectangle()) }
          }
        }
        .frame(maxWidth: .infinity)
      }
      .tabItem { Label("Rows", systemImage: "list.bullet") }
      Text("Other tab").tabItem { Label("Other", systemImage: "circle") }
      // a tap switches them only at the switch
      List(1..<21) { n in
        Toggle(isOn: Binding { false } set: { _ in last = "switch \(n)" }) { Text("Switch \(n)").frame(height: 90) }
      }
      .tabItem { Label("Switches", systemImage: "switch.2") }
    }
    .navigationTitle(last)
    .navigationBarTitleDisplayMode(.inline)
  }
}

// Rows that go below a button SwiftUI draws over them, in the view they are in too.
struct ClippedPage: View {
  @State private var last = "none"
  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack {
          ForEach(1..<21) { n in
            Button("Row \(n)") { last = "row \(n)" }.frame(height: 50)
          }
        }
        .frame(maxWidth: .infinity)
      }
      .frame(height: 200)
      Color.blue.onTapGesture { last = "below" }
    }
    .navigationTitle(last)
    .navigationBarTitleDisplayMode(.inline)
  }
}

// A row that opens a page, with a button at its end that isn't in its name and nothing in its middle.
struct LinksPage: View {
  @State private var last = "none"
  var body: some View {
    List {
      NavigationLink { Text("Opened") } label: {
        HStack {
          Text("Short")
          Spacer()
          Button { last = "mark" } label: { Image(systemName: "circle") }.buttonStyle(.plain).accessibilityLabel("Done")
        }
      }
      .accessibilityIdentifier("link")
    }
    .navigationTitle(last)
    .navigationBarTitleDisplayMode(.inline)
  }
}

// Cards in a lazy stack, each with a button and a menu on it.
struct CardsPage: View {
  @State private var last = "none"
  var body: some View {
    ScrollView(.horizontal) {
      LazyHStack {
        ForEach(1..<9) { n in
          Button { last = "card \(n)" } label: { Color.blue.frame(width: 160, height: 100) }
            .accessibilityLabel("Card \(n)")
            .overlay(alignment: .bottom) {
              HStack {
                Button { last = "mark \(n)" } label: { Image(systemName: "circle").padding(8) }.accessibilityLabel("Mark \(n)")
                Spacer()
                Menu { Button("Later") { last = "later" } } label: { Image(systemName: "ellipsis").padding(8) }.accessibilityLabel("More \(n)")
              }
              .offset(y: 4)
            }
        }
      }
    }
    .frame(height: 100)
    .navigationTitle(last)
    .navigationBarTitleDisplayMode(.inline)
  }
}

// Rows wholly below a wide banner that acts.
struct BannerPage: View {
  @State private var last = "none"
  var body: some View {
    VStack(spacing: 0) {
      Button("Small row") { last = "small" }.frame(height: 40)
      Text("Small text").frame(height: 40).onTapGesture { last = "text" }
      Spacer()
    }
    .overlay(alignment: .top) {
      Button { last = "banner" } label: { Text("Banner").frame(maxWidth: .infinity).frame(height: 120).background(.orange) }
    }
    .navigationTitle(last)
    .navigationBarTitleDisplayMode(.inline)
  }
}

// A panel in a window of its own, which lets touches beside the panel through, over the lower button.
struct PanelPage: View {
  @State private var last = "none"
  @State private var panel: UIWindow?
  var body: some View {
    VStack {
      Button("Panel for a second") { show(for: 1) }
      Button("Panel that stays") { show(for: .infinity) }
      Button("Close panel") { close() }
      Spacer()
      Button("Below") { last = "below" }.frame(height: 60)
    }
    .navigationTitle(last)
    .navigationBarTitleDisplayMode(.inline)
    .onDisappear { close() }
  }

  private func show(for seconds: Double) {
    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
      return
    }
    last = "none"
    let window = PanelWindow(windowScene: scene)
    window.rootViewController = UIHostingController(rootView: VStack {
      Spacer()
      Button { last = "panel" } label: { Text("Notice").frame(maxWidth: .infinity).frame(height: 160).background(.orange) }
    })
    window.rootViewController?.view.backgroundColor = .clear
    window.isHidden = false
    panel = window
    if seconds.isFinite {
      DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { close() }
    }
  }

  private func close() {
    panel?.isHidden = true
    panel = nil
  }

  final class PanelWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      point.y > bounds.height - 200 ? super.hitTest(point, with: event) : nil
    }
  }
}

// A page that is shorter than the screen, with a carousel in its middle, until it has loaded.
struct LoadingPage: View {
  @State private var loaded = false
  var body: some View {
    ScrollView {
      if loaded {
        ForEach(0..<60) { Text("Line \($0)").frame(height: 40) }
      } else {
        Button("Load") { Task { await load() } }.frame(height: 200)
        ScrollView(.horizontal) {
          HStack { ForEach(0..<9) { Text("Card \($0)").frame(width: 150, height: 300).background(.yellow) } }
        }
      }
    }
    .navigationTitle("Loading")
    .navigationBarTitleDisplayMode(.inline)
  }

  private func load() async {
    _ = try? await URLSession.shared.data(from: URL(string: "http://overlays.test/lines")!)
    loaded = true
  }
}

struct PinnedPage: View {
  @State private var last = "none"
  @State private var on: Set<Int> = []
  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        ForEach(1..<41) { n in
          if n.isMultiple(of: 2) {
            Button { last = "row \(n)" } label: { Text("Row \(n)").frame(maxWidth: .infinity).frame(height: 50).contentShape(Rectangle()) }
          } else {
            Toggle("Row \(n)", isOn: Binding { on.contains(n) } set: { _ in on.formSymmetricDifference([n]); last = "row \(n)" }).frame(height: 50)
          }
        }
      }
    }
    .safeAreaInset(edge: .bottom) {
      VStack {
        Button("Pinned button") { last = "pinned" }.buttonStyle(.borderedProminent)
        Button("Below it") { last = "below" }.frame(maxWidth: .infinity)
      }
    }
    .navigationTitle(last)
    .navigationBarTitleDisplayMode(.inline)
  }
}

struct SearchPage: View {
  @State private var query = ""
  private let fruit = ["Apple", "Banana", "Cherry"]
  var body: some View {
    List(fruit.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { Text($0) }
      .navigationTitle("Search")
      .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Fruit")
  }
}

// The field floats at the bottom, and takes touches beside it too.
struct SearchBarPage: View {
  @State private var query = ""
  @State private var last = "none"
  var body: some View {
    List(1..<41) { n in
      Button { last = "row \(n)" } label: { Text("Row \(n)").frame(maxWidth: .infinity, minHeight: 60) }
    }
    .searchable(text: $query)
    .navigationTitle(last)
    .navigationBarTitleDisplayMode(.inline)
  }
}

struct WebPage: View {
  var body: some View {
    WebView().navigationTitle("Web").navigationBarTitleDisplayMode(.inline)
  }

  struct WebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
      let v = WKWebView()
      v.loadHTMLString("""
        <meta name="viewport" content="width=device-width"><h1>Web heading</h1><p>Some <a href="#there">web link</a></p>
        <button onclick="this.textContent = 'Pressed'">Press me</button><input placeholder="Web field">
        <p style="margin-top: 60px" onclick="" ondblclick="this.textContent = 'Tapped twice'">Tap twice</p>
        """, baseURL: nil)
      return v
    }
    func updateUIView(_ v: WKWebView, context: Context) {}
  }
}

// Taps that land somewhere else than the element says.
struct TapsPage: View {
  @State private var log = "none"
  @State private var signIn = false
  @State private var password = ""
  var body: some View {
    VStack(spacing: 20) {
      Text("Last: \(log)").accessibilityIdentifier("last")
      // a small button on a tappable card, merged into one element: the card without a name (the button names the
      // element), with one, as a gesture, and with a name that leaves the button out
      card("merged") { Button { log = "card" } label: { Color.blue.frame(width: 240, height: 70) } }
      card("named") { Button { log = "card" } label: { Text("Open").frame(width: 240, height: 70).background(.blue) } }
      card("tappable") { Text("Title").frame(width: 240, height: 70).background(.blue).onTapGesture { log = "card" } }
      HStack {
        card("poster") { Text("Title").frame(width: 240, height: 70).background(.blue).onTapGesture { log = "card" } }
          .accessibilityLabel("Poster")
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Wall")
      HStack(spacing: 20) {
        Button("Plain") { log = "plain" }.accessibilityIdentifier("plain")
        TileView { log = $0 }.frame(width: 190, height: 60)
      }
      Text("Gesture").onTapGesture { log = "gesture" }.accessibilityIdentifier("gesture")
      Button("Half covered") { log = "half" }
        .frame(width: 240, height: 60)
        .contentShape(Rectangle())
        .accessibilityIdentifier("half")
        .overlay(alignment: .center) { Color.orange.frame(width: 100, height: 60).onTapGesture { log = "cover" } }
      Button("Covered") { log = "covered" }
        .frame(width: 240, height: 60)
        .accessibilityIdentifier("covered")
        .overlay { CoverView { log = "uiview" } }
      Spacer()
    }
    .padding()
    .navigationTitle("Taps")
    .toolbar { Button("Sign in") { signIn = true } }
    .alert("Sign in", isPresented: $signIn) {
      TextField("User", text: .constant(""))
      SecureField("Password", text: $password)
      Button("Log in") { log = "signed in" }
      Button("Cancel", role: .cancel) { log = "cancelled" }
    }
  }

  private func card(_ id: String, @ViewBuilder _ card: () -> some View) -> some View {
    ZStack(alignment: .bottomTrailing) {
      card()
      Button { log = "mark" } label: { Image(systemName: "circle").padding(8) }.accessibilityLabel("Mark as done")
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(id)
  }

  // cells that are one element each, one without a name, with a button in the corner that has no name either
  struct TileView: UIViewRepresentable {
    let tapped: (String) -> Void
    func makeUIView(context: Context) -> UICollectionView {
      let layout = UICollectionViewFlowLayout()
      layout.itemSize = CGSize(width: 90, height: 60)
      let tiles = UICollectionView(frame: .zero, collectionViewLayout: layout)
      tiles.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "tile")
      tiles.dataSource = context.coordinator
      tiles.delegate = context.coordinator
      return tiles
    }
    func updateUIView(_ v: UICollectionView, context: Context) {}
    func makeCoordinator() -> Tiles { Tiles(tapped: tapped) }
  }

  final class Tiles: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
    static let ids = ["tile", "unnamed"]
    let tapped: (String) -> Void
    init(tapped: @escaping (String) -> Void) { self.tapped = tapped }
    func collectionView(_ tiles: UICollectionView, numberOfItemsInSection section: Int) -> Int { Self.ids.count }
    func collectionView(_ tiles: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
      let cell = tiles.dequeueReusableCell(withReuseIdentifier: "tile", for: path)
      let close = UIButton(frame: CGRect(x: 60, y: 0, width: 30, height: 30))
      close.addAction(UIAction { [tapped] _ in tapped("close") }, for: .touchUpInside)
      cell.contentView.addSubview(close)
      cell.contentView.backgroundColor = .systemTeal
      cell.isAccessibilityElement = true
      cell.accessibilityLabel = path.item == 0 ? "Tile" : nil
      cell.accessibilityIdentifier = Self.ids[path.item]
      return cell
    }
    func collectionView(_ tiles: UICollectionView, didSelectItemAt path: IndexPath) { tapped(Self.ids[path.item]) }
  }

  // an opaque UIView without accessibility, over the button below it
  struct CoverView: UIViewRepresentable {
    let tapped: () -> Void
    func makeUIView(context: Context) -> UIControl {
      let c = UIControl()
      c.backgroundColor = .green
      c.addAction(UIAction { _ in tapped() }, for: .touchUpInside)
      return c
    }
    func updateUIView(_ v: UIControl, context: Context) {}
  }
}

// Actions that only VoiceOver names: of a row's swipe, of a card and of cells of UIKit, two with the same name.
struct ActionsPage: View {
  @State private var log = "nothing"
  var body: some View {
    VStack(spacing: 0) {
      Text(log).accessibilityIdentifier("log")
      List {
        Text("Letter")
          .swipeActions { Button("Delete", role: .destructive) { log = "deleted" } }
          .swipeActions(edge: .leading) { Button("Pin") { log = "pinned" } }
          .accessibilityAction(named: "Share") { log = "shared" }
      }
      ZStack(alignment: .bottomTrailing) {
        Button("Open") { log = "opened" }.padding(20)
        Button { log = "marked" } label: { Image(systemName: "circle") }.accessibilityLabel("Mark as done")
      }
      .accessibilityElement(children: .combine)
      .accessibilityAction(named: "Archive") { log = "archived" }
      TableView { log = $0 }.frame(height: 260)
    }
    .navigationTitle("Actions")
    .navigationBarTitleDisplayMode(.inline)
  }

  struct TableView: UIViewControllerRepresentable {
    let done: (String) -> Void
    func makeUIViewController(context: Context) -> Controller {
      let c = Controller(style: .insetGrouped)
      c.done = done
      return c
    }
    func updateUIViewController(_ c: Controller, context: Context) {}

    final class Controller: UITableViewController {
      var done: (String) -> Void = { _ in }
      override func numberOfSections(in t: UITableView) -> Int { 2 }
      override func tableView(_ t: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }
      override func tableView(_ t: UITableView, titleForHeaderInSection section: Int) -> String? { ["Header", "Own"][section] }
      override func tableView(_ t: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.textLabel?.text = ["Swiped cell", "Own cell"][path.section]
        if path.section == 1 {
          cell.isAccessibilityElement = true
          cell.accessibilityLabel = "Own cell"
          cell.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Rename", target: self, selector: #selector(renameCell))] +
            [1, 2].map { _ in UIAccessibilityCustomAction(name: "Copy") { _ in true } }
        }
        return cell
      }
      @objc func renameCell(_ action: UIAccessibilityCustomAction) -> Bool {
        done("renamed by \(action.name)")
        return true
      }
      override func tableView(_ t: UITableView, trailingSwipeActionsConfigurationForRowAt path: IndexPath) -> UISwipeActionsConfiguration? {
        UISwipeActionsConfiguration(actions: [UIContextualAction(style: .normal, title: "Move") { [done] _, _, finished in
          done("moved")
          finished(true)
        }])
      }
    }
  }
}

// What lifts under a finger that stays: rows of a List and of a UITableView, and a tile that goes to a box.
struct DragPage: View {
  @State private var rows = (1..<31).map { "Row \($0)" }
  @State private var box = "empty"
  var body: some View {
    VStack(spacing: 0) {
      Text(rows.prefix(4).joined(separator: ", ")).accessibilityIdentifier("rows")
      List {
        ForEach(rows, id: \.self) { Text($0).contextMenu { Button("Pin") {} } }
          .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
          .onDelete { rows.remove(atOffsets: $0) }
      }
      .frame(height: 260)
      TableView().frame(height: 210)
      HStack {
        Text("Tile").padding().background(.teal).draggable("a tile")
        Spacer()
        Text("Box: \(box)").padding().background(.yellow).accessibilityIdentifier("box")
          .dropDestination(for: String.self) { items, _ in
            box = items.joined()
            return true
          }
      }
      .padding()
    }
    .navigationTitle("Drag")
    .navigationBarTitleDisplayMode(.inline)
  }

  struct TableView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ c: Controller, context: Context) {}

    final class Controller: UITableViewController, UITableViewDragDelegate {
      private var cells = (1..<5).map { "Cell \($0)" }
      override func viewDidLoad() {
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.dragDelegate = self
        tableView.dragInteractionEnabled = true
        tableView.accessibilityIdentifier = "table"
      }
      override func tableView(_ t: UITableView, numberOfRowsInSection section: Int) -> Int { cells.count }
      override func tableView(_ t: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = t.dequeueReusableCell(withIdentifier: "cell", for: path)
        cell.textLabel?.text = cells[path.row]
        return cell
      }
      override func tableView(_ t: UITableView, moveRowAt from: IndexPath, to: IndexPath) {
        cells.insert(cells.remove(at: from.row), at: to.row)
      }
      override func tableView(_ t: UITableView, didSelectRowAt path: IndexPath) {
        t.deselectRow(at: path, animated: false)
        t.accessibilityLabel = "Chosen: \(path.row)"
      }
      func tableView(_ t: UITableView, itemsForBeginning session: UIDragSession, at path: IndexPath) -> [UIDragItem] {
        [UIDragItem(itemProvider: NSItemProvider())]
      }
    }
  }
}

/// Stops the thread that draws the screen, as a frame does that takes long to draw.
private func holdDisplay(for seconds: Double) {
  var threads: thread_act_array_t?, count: mach_msg_type_number_t = 0
  task_threads(mach_task_self_, &threads, &count)
  for i in 0..<Int(count) {
    var name = [CChar](repeating: 0, count: 64)
    if let thread = pthread_from_mach_thread_np(threads![i]), pthread_getname_np(thread, &name, name.count) == 0,
       String(cString: name).hasPrefix("com.apple.coreanimation.display") {
      let port = threads![i]
      DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { thread_resume(port) }
      thread_suspend(port)
    }
  }
}

// UIKit animations, in which it drops touches, and what an app shows a moment after a tap.
struct MovingPage: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> Controller { Controller() }
  func updateUIViewController(_ c: Controller, context: Context) {}

  final class Controller: UIViewController, UIPopoverPresentationControllerDelegate {
    private let status = UILabel()
    private let panel = UIView()
    private var taps = 0

    override func viewDidLoad() {
      status.text = "ready"
      status.accessibilityIdentifier = "moving"
      add(status, at: 100, to: view)
      panel.frame = CGRect(x: 0, y: 150, width: 370, height: 50)
      panel.backgroundColor = .yellow
      view.addSubview(panel)
      button("Inside", at: 5, in: panel) { [self] in
        taps += 1
        status.text = "\(taps) taps"
      }
      button("Colour", at: 260) { [panel] in
        UIView.animate(withDuration: 1) { panel.backgroundColor = panel.backgroundColor == .yellow ? .green : .yellow }
      }
      button("Slide", at: 310) { [panel, status] in
        UIView.animate(withDuration: 1) {
          panel.frame.origin.y = panel.frame.origin.y == 150 ? 205 : 150
        } completion: { _ in
          status.text = "slid"
        }
      }
      for ms in [150, 250] {
        button("After \(ms)", at: ms == 150 ? 360 : 410) { [self] in answer(after: ms) }
      }
      button("Count", at: 460) { [self] in count(20) }
      button("Connect", at: 510) { [self] in connect() }
      button("Slow frame", at: 560) { [status] in
        holdDisplay(for: 1)
        status.text = "drawn late"
      }
    }

    private func add(_ v: UIView, at y: CGFloat, to container: UIView) {
      v.frame = CGRect(x: 20, y: y, width: 200, height: 40)
      container.addSubview(v)
    }

    private func button(_ title: String, at y: CGFloat, in container: UIView? = nil, _ action: @escaping () -> Void) {
      add(UIButton(configuration: .filled(), primaryAction: UIAction(title: title) { _ in action() }), at: y, to: container ?? view)
    }

    private func answer(after ms: Int) {
      let start = Date()
      status.text = "asking"
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { [status] in
        status.text = "answered after \(Int(Date().timeIntervalSince(start) * 1000)) ms"
      }
    }

    private func count(_ left: Int) {
      status.text = left > 0 ? "\(left) left" : "counted"
      if left > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [self] in count(left - 1) }
      }
    }

    // a popover that goes away by itself
    private func connect() {
      let c = UIViewController(), text = UILabel()
      text.text = "Connecting"
      add(text, at: 20, to: c.view)
      c.preferredContentSize = CGSize(width: 240, height: 80)
      c.modalPresentationStyle = .popover
      c.popoverPresentationController!.sourceView = status
      c.popoverPresentationController!.delegate = self
      present(c, animated: true)
      DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { c.dismiss(animated: true) }
    }

    func adaptivePresentationStyle(for c: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }
  }
}

// How long animations of half a second and a sheet take beside a timer of half a second, in ms, and the order in which
// completion handlers run.
struct SpeedPage: View {
  @State private var result = "not measured"
  @State private var moved = false
  private let names = ["uikit", "swiftui", "sheet", "timer"]

  var body: some View {
    VStack {
      Text(result).accessibilityIdentifier("speed")
      Color.blue.frame(width: 40, height: 40).offset(x: moved ? 100 : 0)
      Button("Measure", action: measure)
    }
  }

  private func measure() {
    guard let root = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.rootViewController else {
      return
    }
    result = "measuring"
    let start = Date()
    let boxes = (0..<4).map { _ in UIView(frame: CGRect(x: 0, y: 0, width: 20, height: 20)) }
    boxes.forEach(root.view.addSubview)
    var took: [String: Int] = [:], order: [String] = [], laps = 0, lapsInTime = 0

    func finish(_ name: String) {
      took[name] = Int(Date().timeIntervalSince(start) * 1000)
      if took.count == names.count {
        boxes.forEach { $0.removeFromSuperview() }
        root.dismiss(animated: false)
        result = names.map { "\($0) \(took[$0]!)" }.joined(separator: ", ") + ", laps \(lapsInTime), \(order.joined(separator: " "))"
      }
    }
    func lap() {
      UIView.animate(withDuration: 0.1) { boxes[3].alpha = laps % 2 == 0 ? 0.5 : 1 } completion: { _ in
        laps += 1
        if took.count < names.count {
          lap()
        }
      }
    }

    UIView.animate(withDuration: 0.5) { boxes[0].frame.origin.y = 100 } completion: { _ in finish("uikit") }
    withAnimation(.linear(duration: 0.5)) { moved.toggle() } completion: { finish("swiftui") }
    root.present(UIViewController(), animated: true) { finish("sheet") }
    UIView.animate(withDuration: 0.1) { boxes[1].frame.origin.x = 100 } completion: { _ in
      order.append("first")
      UIView.animate(withDuration: 0.1) { boxes[2].frame.origin.x = 100 } completion: { _ in order.append("second") }
    }
    lap()
    order.append("started")
    Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
      lapsInTime = laps
      finish("timer")
    }
  }
}

// Blurs, glass and opaque cards over rows, and what is on them and behind them.
struct SurfacesPage: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> Controller { Controller() }
  func updateUIViewController(_ c: Controller, context: Context) {}

  final class Controller: UIViewController {
    override func viewDidLoad() {
      for i in 0..<9 {
        let row = label("Behind \(i)", CGRect(x: 0, y: 110 + CGFloat(i) * 40, width: 402, height: 40), in: view)
        row.backgroundColor = i % 2 == 0 ? .systemYellow : .systemGreen
      }
      let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
      surface(blur, "Blur", at: 120)
      let vibrancy = UIVisualEffectView(effect: UIVibrancyEffect(blurEffect: UIBlurEffect(style: .systemMaterial)))
      vibrancy.frame = CGRect(x: 180, y: 5, width: 50, height: 60)
      blur.contentView.addSubview(vibrancy)
      _ = label("Vibrant", vibrancy.bounds, in: vibrancy.contentView)
      if #available(iOS 26.0, *) {
        surface(UIVisualEffectView(effect: UIGlassEffect()), "Glass", at: 200)
        button(.glass(), "UIKit glass", CGRect(x: 40, y: 290, width: 140, height: 50))
        button(.prominentGlass(), "Prominent", CGRect(x: 200, y: 290, width: 140, height: 50))
      }
      button(.plain(), "Under", CGRect(x: 100, y: 375, width: 80, height: 30))
      var card = UIButton.Configuration.filled()
      card.background.cornerRadius = 0
      button(card, "Card", CGRect(x: 40, y: 360, width: 300, height: 90))
      label("Badge", CGRect(x: 50, y: 420, width: 60, height: 24), in: view).backgroundColor = .white

      let host = UIHostingController(rootView: Surfaces())
      addChild(host)
      host.view.frame = CGRect(x: 0, y: 480, width: 402, height: 390)
      view.addSubview(host.view)
      host.didMove(toParent: self)
    }

    private func label(_ text: String, _ frame: CGRect, in container: UIView) -> UILabel {
      let l = UILabel(frame: frame)
      l.text = text
      container.addSubview(l)
      return l
    }

    private func button(_ configuration: UIButton.Configuration, _ title: String, _ frame: CGRect, in container: UIView? = nil) {
      let b = UIButton(configuration: configuration, primaryAction: UIAction(title: title) { _ in })
      b.frame = frame
      (container ?? view).addSubview(b)
    }

    private func surface(_ v: UIVisualEffectView, _ name: String, at y: CGFloat) {
      v.frame = CGRect(x: 40, y: y, width: 320, height: 70)
      _ = label("\(name) text", CGRect(x: 20, y: 15, width: 110, height: 40), in: v.contentView)
      button(.filled(), "\(name) button", CGRect(x: 235, y: 15, width: 80, height: 40), in: v.contentView)
      view.addSubview(v)
    }
  }

  struct Surfaces: View {
    var body: some View {
      ZStack(alignment: .top) {
        VStack(spacing: 0) {
          ForEach(0..<9) { i in
            Button {} label: { Text("Line \(i)").frame(maxWidth: .infinity, minHeight: 40).background(i % 2 == 0 ? Color.yellow : .green) }
          }
        }
        VStack(spacing: 20) {
          Text("Material").padding(25).background(.regularMaterial)
          if #available(iOS 26.0, *) {
            HStack(spacing: 30) {
              Button("Swift glass") {}.buttonStyle(.glass)
              Button("Star", systemImage: "star") {}.labelStyle(.iconOnly).buttonStyle(.glassProminent)
            }
            Text("On glass").padding(25).glassEffect()
            GlassEffectContainer {
              HStack(spacing: 4) {
                Text("One").padding(12).glassEffect()
                Text("Two").padding(12).glassEffect()
              }
            }
          }
          Text("Opaque").padding(20).background(.white)
        }
        VStack { Text("Party 🎉"); Text("Slanted").italic(); Text("Čas") }.frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

// Mistakes that app.audit() finds, and beside each what only looks like one.
struct AuditPage: View {
  @State private var text = ""
  @State private var asks = false
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 50) {
        Button {} label: { Circle().fill(.blue).frame(width: 44, height: 44) }
        Button {} label: { Image(systemName: "xmark").frame(width: 16, height: 16) }.accessibilityLabel("Close")
        TextField("Placeholder", text: $text, axis: .vertical)
      }
      HStack(spacing: 50) {
        Text("Paid yesterday").foregroundStyle(.yellow)
        Text("Due in a week").foregroundStyle(.secondary)
        Button("Disabled") {}.disabled(true)
      }
      HStack(spacing: 50) {
        Button("Send a reminder") {}.lineLimit(1).frame(width: 90)
        Button("Loading…") {}
        Button("•••• 4242") {}
      }
      Button {} label: { VStack(alignment: .leading) { Text("The title of a film"); Text("And its year") }.lineLimit(1).frame(width: 110) }
      HStack(spacing: 50) {
        Image(systemName: "person.3.fill")
        Image(systemName: "ellipsis")
        Button("On a picture") {}.padding().background(LinearGradient(colors: [.red, .yellow], startPoint: .leading, endPoint: .trailing))
      }
      .foregroundStyle(.yellow)
      HStack(spacing: 50) {
        Text("Under a veil").padding().overlay(.white.opacity(0.8))
        Text("★★★★★").foregroundStyle(.yellow)
        Canvas { context, size in
          let line = Path { $0.addLines([CGPoint(x: 0, y: 5), CGPoint(x: size.width, y: 5)]) }
          context.stroke(line, with: .color(.yellow), style: StrokeStyle(lineWidth: 3, dash: [8]))
        }
        .frame(width: 60, height: 10).accessibilityElement().accessibilityLabel("Dashed line")
      }
      TouchButtons().frame(height: 40)
      Spacer()
    }
    .padding()
    .toolbar { Button("Ask") { asks = true } }
    .alert("Sure?", isPresented: $asks) {}
  }
}

// Two small buttons of UIKit's, the second of which takes touches around it, one that is only for show, and one of UIKit's without a name.
struct TouchButtons: UIViewRepresentable {
  final class Wide: UIButton {
    override func point(inside p: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: -14, dy: -14).contains(p) }
  }
  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    for (i, button) in [UIButton(type: .system), Wide(type: .system)].enumerated() {
      button.setImage(UIImage(systemName: ["minus", "plus"][i]), for: .normal)
      button.accessibilityLabel = ["Fewer", "More"][i]
      button.frame = CGRect(x: 14 + i * 80, y: 12, width: 16, height: 16)
      view.addSubview(button)
    }
    let star = UIButton(type: .system), shown = UIView(frame: CGRect(x: 160, y: 12, width: 16, height: 16)), pages = UIPageControl()
    star.setImage(UIImage(systemName: "star"), for: .normal)
    star.accessibilityLabel = "Star"
    star.frame = shown.bounds
    shown.isUserInteractionEnabled = false
    shown.addSubview(star)
    pages.numberOfPages = 3
    pages.pageIndicatorTintColor = .lightGray
    pages.currentPageIndicatorTintColor = .black
    pages.sizeToFit()
    pages.center = CGPoint(x: 270, y: 20)
    pages.autoresizingMask = []
    view.addSubview(shown)
    view.addSubview(pages)
    return view
  }
  func updateUIView(_ view: UIView, context: Context) {}
}
