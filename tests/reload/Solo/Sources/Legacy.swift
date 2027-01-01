import SwiftUI
import UIKit

struct LegacyScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> LegacyController {
        LegacyController()
    }

    func updateUIViewController(_ controller: LegacyController, context: Context) {}
}

class LegacyController: UIViewController, UITableViewDataSource {
    private let label = UILabel()
    private let table = UITableView()
    private let drawer = DrawerController()   // not a child of this one
    private let equal = [EqualLabel(), EqualLabel()]
    private var layouts = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(label)
        view.addSubview(table)
        view.addSubview(drawer.view)
        equal.forEach(view.addSubview)
        table.dataSource = self
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layouts += 1
        label.frame = CGRect(x: 20, y: 120, width: 350, height: 30)
        table.frame = CGRect(x: 0, y: 160, width: 402, height: 300)
        drawer.view.frame = CGRect(x: 20, y: 480, width: 350, height: 30)
        for (index, label) in equal.enumerated() {
            label.tag = index
            label.frame = CGRect(x: 20 + 180 * index, y: 520, width: 170, height: 30)
        }
        label.text = caption()
    }

    func caption() -> String {
        "legacy caption"
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        2
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.textLabel?.text = "row \(indexPath.row)"
        return cell
    }
}

class DrawerController: UIViewController {
    private let label = UILabel(frame: CGRect(x: 0, y: 0, width: 350, height: 30))
    private var drawings = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(label)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        label.text = "\(note()), \(drawings) times injected"
    }

    func note() -> String {
        "drawer caption"
    }

    @objc func injected() {
        drawings += 1
    }
}

class EqualLabel: UILabel {
    override var hash: Int { 1 }

    override func isEqual(_ object: Any?) -> Bool {
        object is EqualLabel
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        text = "twin \(tag)"
    }
}
