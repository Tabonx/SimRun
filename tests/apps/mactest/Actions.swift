// Actions that only VoiceOver names (tests/checks/mac-actions.js): of a row's swipe in a list of SwiftUI and in a table of AppKit, and of elements.
import SwiftUI

struct ActionsView: View {
  @State var did = "nothing"
  var body: some View {
    VStack {
      Text(did).accessibilityIdentifier("did")
      Button("Offer") {}.accessibilityAction(named: "Archive") { did = "archived" }
      Button("Plain") {}
      List {
        HStack { Text("Nested") }
          .accessibilityElement(children: .contain).accessibilityAction(named: "Tidy") { did = "tidied" }
        ForEach(["Letter", "Photo"], id: \.self) { name in
          HStack { Text(name); Text("new"); Button("Info") {} }
            .swipeActions { Button("Delete", role: .destructive) { did = "deleted \(name)" } }
            .swipeActions(edge: .leading) { Button("Pin") { did = "pinned \(name)" } }
            .accessibilityAction(named: "Share") { did = "shared \(name)" }
        }
      }.frame(height: 120)
      HStack { Button("Bin") {}.accessibilityAction(named: "Delete") { did = "deleted Bin" } }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isButton).accessibilityLabel("Tile")
      HStack { Text("First"); Text("Last") }
        .accessibilityElement(children: .contain).accessibilityLabel("Card").accessibilityAction(named: "Move up") { did = "moved up" }
      SwipedTable { did = $0 }.frame(height: 90)
    }.padding().frame(width: 600)
  }
}

struct SwipedTable: NSViewRepresentable {
  let done: (String) -> Void
  func makeCoordinator() -> Rows { Rows(done) }
  func makeNSView(context: Context) -> NSScrollView {
    let table = NSTableView(), scroll = NSScrollView()
    for name in ["Cell", "Note", "Left", "Right", "Press", "Own"] { table.addTableColumn(NSTableColumn(identifier: .init(name))) }
    table.headerView = nil
    table.dataSource = context.coordinator
    table.delegate = context.coordinator
    scroll.documentView = table
    return scroll
  }
  func updateNSView(_ view: NSScrollView, context: Context) {}

  final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let done: (String) -> Void
    init(_ done: @escaping (String) -> Void) { self.done = done }
    func numberOfRows(in table: NSTableView) -> Int { 1 }
    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      let name = column!.identifier.rawValue
      if name == "Own" {
        let cell = NSTableCellView()
        cell.addSubview(NSTextField(labelWithString: name))
        cell.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Archive") { [done] in done("archived the cell"); return true }])
        return cell
      }
      let text = name == "Press" ? NSButton(title: name, target: nil, action: nil) : NSTextField(labelWithString: name)
      text.setAccessibilityIdentifier(["Left", "Right"].contains(name) ? name : nil)
      text.setAccessibilityCustomActions((name == "Cell" ? [NSAccessibilityCustomAction(name: "Rename", target: self, selector: #selector(rename))] : []) +
        [NSAccessibilityCustomAction(name: "Copy") { [done] in done("copied \(name)"); return true }])
      return text
    }
    @objc func rename() -> Bool {
      let alert = NSAlert()
      alert.messageText = "Rename it?"
      alert.runModal()
      done("renamed")
      return true
    }
    func tableView(_ table: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge) -> [NSTableViewRowAction] {
      edge == .leading ? [] : [NSTableViewRowAction(style: .regular, title: "Move") { [done] _, _ in done("moved") }]
    }
  }
}
