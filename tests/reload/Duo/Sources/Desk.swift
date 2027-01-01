#if os(macOS)
import AppKit
import SwiftUI

struct Desk: NSViewControllerRepresentable {
    func makeNSViewController(context: Context) -> DeskController {
        DeskController()
    }

    func updateNSViewController(_ controller: DeskController, context: Context) {}
}

class DeskController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let label = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private var layouts = 0
    private let drawer = DrawerController()   // not a child of this one

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: .init("name")))
        table.dataSource = self
        table.delegate = self
        view = NSStackView(views: [label, table, drawer.view])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layouts += 1
        label.stringValue = caption()
    }

    func caption() -> String {
        "desk caption"
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        2
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: "row \(row)")
    }
}

class DrawerController: NSViewController {
    private let label = NSTextField(labelWithString: "")
    private var drawings = 0

    override func loadView() {
        view = NSStackView(views: [label])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        label.stringValue = "\(caption()), \(drawings) times injected"
    }

    func caption() -> String {
        "drawer caption"
    }

    @objc func injected() {
        drawings += 1
    }
}
#endif
