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
    private var layouts = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(label)
        view.addSubview(table)
        table.dataSource = self
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layouts += 1
        label.frame = CGRect(x: 20, y: 120, width: 350, height: 30)
        table.frame = CGRect(x: 0, y: 160, width: 402, height: 300)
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
