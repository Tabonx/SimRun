import SwiftUI
import UIKit

@main struct ListsApp: App {
  var body: some Scene {
    WindowGroup { Root() }
  }
}

@objc(Page) final class Page: NSObject, ObservableObject {
  static let shared = Page()
  @Published var kind = ""
  @Published var rows = 1
  @objc static func show(_ kind: String, rows: Int) {
    (shared.kind, shared.rows) = (kind, rows)
  }
  @objc static func showLateRows() {
    let window = (UIApplication.shared.connectedScenes.first as! UIWindowScene).keyWindow!
    window.addSubview(LateRows(frame: window.bounds))
  }
}

struct Root: View {
  @ObservedObject var page = Page.shared

  var body: some View {
    content.id("\(page.kind) \(page.rows)")
  }
  private var rows: some View {
    ForEach(1...page.rows, id: \.self) { Text("Row \($0)") }
  }
  private var text: some View {
    TextEditor(text: .constant((1...200).map { "Line \($0)" }.joined(separator: "\n")))
  }
  @ViewBuilder private var content: some View {
    switch page.kind {
    case "list": List { rows }.listStyle(.plain)
    case "above a panel": VStack(spacing: 0) {
      List { rows }.listStyle(.plain)
      Button("Pay") {}.frame(height: 300, alignment: .bottom)
    }
    case "around a text": List {
      text.frame(height: 300)
      rows
    }.listStyle(.plain)
    case "text": text
    case "wheel": Picker("Wheel", selection: .constant(3)) { rows }.pickerStyle(.wheel)
    case "table", "table with a footer", "chat", "grid", "shelves": Controller(kind: page.kind, rows: page.rows).ignoresSafeArea()
    default: Text("Empty")
    }
  }
}

// Only the rows in sight exist, and they come 70 ms after each page.
final class LateRows: UIScrollView, UIScrollViewDelegate {
  private var pages = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    (backgroundColor, showsVerticalScrollIndicator, delegate) = (.white, false, self)
    for i in 0..<100 {
      let row = UILabel(frame: CGRect(x: 20, y: i * 50, width: 200, height: 44))
      row.text = "Late \(i + 1)"
      addSubview(row)
    }
    contentSize = CGSize(width: 300, height: 100 * 50)
    scrollViewDidScroll(self)
  }
  required init?(coder: NSCoder) { fatalError() }

  func scrollViewDidScroll(_ view: UIScrollView) {
    subviews.forEach { $0.isHidden = true }
    pages += 1
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) { [self, page = pages] in
      subviews.forEach { $0.isHidden = page != pages || !$0.frame.intersects(bounds) }
    }
  }
}

struct Controller: UIViewControllerRepresentable {
  let kind: String, rows: Int

  func makeUIViewController(context: Context) -> UIViewController {
    switch kind {
    case "table", "table with a footer": return TableController(rows: rows, footer: kind != "table")
    case "chat":   // upside down, and so is each row
      let controller = TableController(rows: rows, footer: false)
      controller.tableView.transform = CGAffineTransform(scaleX: 1, y: -1)
      return controller
    case "grid":
      let layout = UICollectionViewFlowLayout()
      layout.itemSize = CGSize(width: 120, height: 120)
      return CellsController(layout, sections: 1, cells: rows)
    default:
      let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
      let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .absolute(150), heightDimension: .absolute(200)), subitems: [item])
      let section = NSCollectionLayoutSection(group: group)
      section.orthogonalScrollingBehavior = .continuous
      return CellsController(UICollectionViewCompositionalLayout(section: section), sections: rows, cells: 20)
    }
  }
  func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

final class TableController: UITableViewController {
  let rows: Int, footer: Bool
  init(rows: Int, footer: Bool) {
    (self.rows, self.footer) = (rows, footer)
    super.init(style: footer ? .grouped : .plain)   // a plain one keeps the footer on screen
    tableView.rowHeight = 50
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
  }
  required init?(coder: NSCoder) { fatalError() }
  override func tableView(_ table: UITableView, numberOfRowsInSection section: Int) -> Int { rows }
  override func tableView(_ table: UITableView, heightForFooterInSection section: Int) -> CGFloat { footer ? 300 : 0 }
  override func tableView(_ table: UITableView, viewForFooterInSection section: Int) -> UIView? {
    footer ? UIButton(type: .system, primaryAction: UIAction(title: "Delete account") { _ in }) : nil
  }
  override func tableView(_ table: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
    let cell = table.dequeueReusableCell(withIdentifier: "row", for: path)
    cell.textLabel?.text = "Row \(path.row + 1)"
    cell.transform = table.transform
    return cell
  }
}

final class CellsController: UICollectionViewController {
  let sections: Int, cells: Int
  init(_ layout: UICollectionViewLayout, sections: Int, cells: Int) {
    (self.sections, self.cells) = (sections, cells)
    super.init(collectionViewLayout: layout)
    collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "cell")
  }
  required init?(coder: NSCoder) { fatalError() }
  override func numberOfSections(in collection: UICollectionView) -> Int { sections }
  override func collectionView(_ collection: UICollectionView, numberOfItemsInSection section: Int) -> Int { cells }
  override func collectionView(_ collection: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
    let cell = collection.dequeueReusableCell(withReuseIdentifier: "cell", for: path)
    cell.isAccessibilityElement = true
    cell.accessibilityLabel = "Cell \(path.section).\(path.item)"
    return cell
  }
}
