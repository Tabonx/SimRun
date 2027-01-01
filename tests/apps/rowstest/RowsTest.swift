import SwiftUI
import WebKit

// The same rows in every kind of list, a text and a button each. They all look alike, only their value is the number of the row, which no
// ref goes by. It is drawn, but not spoken.
@Observable final class Rows {
  static let shared = Rows()
  var kind = ""
  var shown: [Int] = []
  var count = 0
  var used = -1
  var silent = false   // the rows don't say their number
  func value(_ n: Int) -> String { silent ? "" : "\(n % 100)" }   // 110 says the same as 10
  var name: String { "\(count / 2)" }   // so that an odd count changes the rows but not what they are called
}

@objc(Probe) final class Probe: NSObject {
  @objc static func show(_ kind: String, _ rows: [Int], _ count: Int, _ silent: Bool) {
    Rows.shared.shown = rows
    Rows.shared.silent = silent
    Rows.shared.count = count
    Rows.shared.kind = kind
  }
  @objc static func used() -> Int { Rows.shared.used }
}

struct Row: View {
  let n: Int
  var body: some View {
    HStack {
      Text("\(n)").accessibilityHidden(true)
      Text("Jar \(Rows.shared.name)").accessibilityValue(Rows.shared.value(n))
      if Rows.shared.count % 2 == 0 {   // another button, which looks the same
        use
      } else {
        use
      }
    }.frame(height: 44)
  }
  var use: some View {
    Button("Use") { Rows.shared.used = n }.accessibilityIdentifier("use \(Rows.shared.name)").accessibilityValue(Rows.shared.value(n)).buttonStyle(.borderless)
  }
}

final class Content: UIView {
  let number = UILabel(), label = UILabel(), button = UIButton(type: .system)
  var n = 0
  override init(frame: CGRect) {
    super.init(frame: frame)
    label.text = "Jar"
    label.frame = CGRect(x: 60, y: 0, width: 100, height: 44)
    button.setTitle("Use", for: .normal)
    button.frame = CGRect(x: 150, y: 0, width: 100, height: 44)
    button.addAction(UIAction { [unowned self] _ in Rows.shared.used = n }, for: .touchUpInside)
    number.frame = CGRect(x: 20, y: 0, width: 40, height: 44)
    number.isAccessibilityElement = false
    addSubview(number)
    addSubview(label)
    addSubview(button)
  }
  required init?(coder: NSCoder) { fatalError() }
  static func fill(_ cell: UIView, _ n: Int) {
    let content = cell.subviews.compactMap { $0 as? Content }.first ?? Content(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
    if content.superview == nil {
      cell.addSubview(content)
    }
    if cell.bounds.width < 100 {   // a tile, with the button only
      content.label.isHidden = true
      content.number.isHidden = true
      content.button.frame.origin.x = 0
    }
    content.n = n
    content.number.text = "\(n)"
    content.label.text = "Jar \(Rows.shared.name)"
    content.label.accessibilityValue = Rows.shared.value(n)
    content.button.accessibilityValue = Rows.shared.value(n)
    content.button.accessibilityIdentifier = "use \(Rows.shared.name)"
  }
}

final class Cell: UITableViewCell {
  @objc let view = UIView()   // of the same name as that of an item in AppKit
}

// A row with a list in it
final class Shelf: UITableViewCell {
  let source = Collection.Source()
  lazy var tiles = Collection.make(source, CGSize(width: 80, height: 44), .horizontal)
  func fill(_ rows: [Int]) {
    if tiles.superview == nil {
      tiles.frame = CGRect(x: 0, y: 0, width: 390, height: 50)
      contentView.addSubview(tiles)
    }
    source.rows = rows
    tiles.reloadData()
  }
}

// A row with a web page in it, which stays when the cell is used for another row
final class PageCell: UICollectionViewCell {
  lazy var page = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 50))
  func fill() {
    if page.superview == nil {
      contentView.addSubview(page)
      page.loadHTMLString("<button>Open</button><button>Open</button>", baseURL: nil)
    }
  }
}

// With `reloadData`, or a diffable data source, which knows the rows that stay
struct Table: UIViewRepresentable {
  let diffable: Bool, rows: [Int], count: Int
  var shelves = false, byPlace = false   // fills the cells of the same places anew, instead of `reloadData`
  final class Source: NSObject, UITableViewDataSource {
    var rows: [Int] = [], shelves = false
    var diffable: UITableViewDiffableDataSource<Int, Int>?
    func tableView(_ table: UITableView, numberOfRowsInSection section: Int) -> Int { shelves ? 1 : rows.count }
    func tableView(_ table: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
      guard shelves else { return cell(table, path, rows[path.row]) }
      let shelf = table.dequeueReusableCell(withIdentifier: "shelf", for: path) as! Shelf
      shelf.fill(rows)
      return shelf
    }
    func cell(_ table: UITableView, _ path: IndexPath, _ n: Int) -> UITableViewCell {
      let cell = table.dequeueReusableCell(withIdentifier: "row", for: path)
      Content.fill(cell.contentView, n)
      return cell
    }
  }
  func makeCoordinator() -> Source { Source() }
  func makeUIView(context: Context) -> UITableView {
    let table = UITableView(), source = context.coordinator
    table.register(Cell.self, forCellReuseIdentifier: "row")
    table.register(Shelf.self, forCellReuseIdentifier: "shelf")
    table.rowHeight = shelves ? 50 : 44
    source.shelves = shelves
    if diffable {
      source.diffable = UITableViewDiffableDataSource(tableView: table) { source.cell($0, $1, $2) }
    } else {
      table.dataSource = source
    }
    return table
  }
  func updateUIView(_ table: UITableView, context: Context) {
    context.coordinator.rows = rows
    if let source = context.coordinator.diffable {
      var now = NSDiffableDataSourceSnapshot<Int, Int>()
      now.appendSections([0])
      now.appendItems(rows)
      now.reconfigureItems(source.snapshot().itemIdentifiers.filter(rows.contains))
      source.apply(now, animatingDifferences: false)
    } else {
      byPlace && !table.visibleCells.isEmpty ? table.reconfigureRows(at: table.indexPathsForVisibleRows!) : table.reloadData()
    }
  }
}

struct Collection: UIViewRepresentable {
  let diffable: Bool, rows: [Int], count: Int
  var byPlace = false, pages = false
  final class Source: NSObject, UICollectionViewDataSource {
    var rows: [Int] = [], pages = false
    var diffable: UICollectionViewDiffableDataSource<Int, Int>?
    func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }
    func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell { cell(view, path, rows[path.item]) }
    func cell(_ view: UICollectionView, _ path: IndexPath, _ n: Int) -> UICollectionViewCell {
      let cell = view.dequeueReusableCell(withReuseIdentifier: pages ? "page" : "row", for: path)
      if let page = cell as? PageCell {
        page.fill()
        return page
      }
      Content.fill(cell.contentView, n)
      return cell
    }
  }
  func makeCoordinator() -> Source { Source() }
  static func make(_ source: Source, _ size: CGSize, _ direction: UICollectionView.ScrollDirection) -> UICollectionView {
    let layout = UICollectionViewFlowLayout()
    layout.itemSize = size
    layout.scrollDirection = direction
    let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
    view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "row")
    view.register(PageCell.self, forCellWithReuseIdentifier: "page")
    view.dataSource = source
    return view
  }
  func makeUIView(context: Context) -> UICollectionView {
    let source = context.coordinator, view = Self.make(source, CGSize(width: 300, height: 44), .vertical)
    source.pages = pages
    if diffable {
      source.diffable = UICollectionViewDiffableDataSource(collectionView: view) { source.cell($0, $1, $2) }
    }
    return view
  }
  func updateUIView(_ view: UICollectionView, context: Context) {
    context.coordinator.rows = rows
    if let source = context.coordinator.diffable {
      var now = NSDiffableDataSourceSnapshot<Int, Int>()
      now.appendSections([0])
      now.appendItems(rows)
      now.reconfigureItems(source.snapshot().itemIdentifiers.filter(rows.contains))
      source.apply(now, animatingDifferences: false)
    } else {
      byPlace && !view.visibleCells.isEmpty ? view.reconfigureItems(at: view.indexPathsForVisibleItems) : view.reloadData()
    }
  }
}

// Views that are used again for other rows, under another tag, as React Native does
struct Recycled: UIViewRepresentable {
  let rows: [Int], count: Int
  final class Source {
    var shown: [Int: UIView] = [:], spare: [UIView] = [], tag = 0
    func next() -> Int {
      tag += 1
      return tag
    }
  }
  func makeCoordinator() -> Source { Source() }
  func makeUIView(context: Context) -> UIScrollView { UIScrollView() }
  func updateUIView(_ view: UIScrollView, context: Context) {
    let source = context.coordinator
    for (n, row) in source.shown where !rows.contains(n) {
      row.removeFromSuperview()
      source.shown[n] = nil
      source.spare.append(row)
    }
    for (i, n) in rows.enumerated() {
      let row = source.shown[n] ?? source.spare.popLast() ?? UIView()
      row.frame = CGRect(x: 0, y: 44 * i, width: 300, height: 44)
      Content.fill(row, n)
      if source.shown[n] == nil, let content = row.subviews.first as? Content {
        content.label.tag = source.next()
        content.tag = source.next()   // the button has none of its own
        source.shown[n] = row
        view.addSubview(row)
      }
    }
    view.contentSize = CGSize(width: 300, height: 44 * rows.count)
  }
}

struct Screen: View {
  let rows = Rows.shared
  var body: some View {
    switch rows.kind {
    case "table": Table(diffable: false, rows: rows.shown, count: rows.count)
    case "diffable table": Table(diffable: true, rows: rows.shown, count: rows.count)
    case "table by place": Table(diffable: false, rows: rows.shown, count: rows.count, byPlace: true)
    case "collection by place": Collection(diffable: false, rows: rows.shown, count: rows.count, byPlace: true)
    case "shelf": Table(diffable: false, rows: rows.shown, count: rows.count, shelves: true)
    case "pages": Collection(diffable: false, rows: rows.shown, count: rows.count, pages: true)
    case "collection": Collection(diffable: false, rows: rows.shown, count: rows.count)
    case "diffable collection": Collection(diffable: true, rows: rows.shown, count: rows.count)
    case "recycled": Recycled(rows: rows.shown, count: rows.count)
    case "list": List(rows.shown, id: \.self) { Row(n: $0) }
    case "lazy stack": ScrollView { LazyVStack { ForEach(rows.shown, id: \.self) { Row(n: $0) } } }
    case "stack": ScrollView { VStack { ForEach(rows.shown, id: \.self) { Row(n: $0) } } }
    default: Text("Nothing")
    }
  }
}

@main struct RowsTest: App {
  var body: some Scene { WindowGroup { Screen() } }
}
