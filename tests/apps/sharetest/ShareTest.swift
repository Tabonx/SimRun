import SwiftUI
import UIKit

// The share sheet as apps show it: SwiftUI's ShareLink and UIActivityViewController with an activity of the app's own
// (tests/checks/share.sh).
@main
struct ShareTestApp: App {
  @State private var status = "nothing shared"

  var body: some Scene {
    WindowGroup {
      NavigationStack {
        List {
          Text(status).accessibilityIdentifier("status")
          ShareLink("Link", item: link, subject: Text("Article"))
          Button("Text") { share(["Shared words"]) }
          Button("Image") { share([picture]) }
          Button("File") { share([file]) }
          Button("Without Copy") { share(["Shared words"], excluding: [.copyToPasteboard]) }
        }
        .toolbar { ShareLink("Toolbar", item: link) }
      }
    }
  }

  private let link = URL(string: "https://example.com/article")!

  private var picture: UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100)).image { context in
      UIColor.systemTeal.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
    }
  }

  private var file: URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Report.txt")
    try! Data("numbers".utf8).write(to: url)
    return url
  }

  private func share(_ items: [Any], excluding excluded: [UIActivity.ActivityType] = []) {
    let sheet = UIActivityViewController(activityItems: items, applicationActivities: [StampActivity()])
    sheet.excludedActivityTypes = excluded
    sheet.completionWithItemsHandler = { type, completed, _, error in
      status = "\(type?.rawValue ?? "none") \(completed ? "completed" : "cancelled")" + (error.map { " \($0)" } ?? "")
    }
    let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
    let page = scene!.keyWindow!.rootViewController!
    sheet.popoverPresentationController?.sourceView = page.view
    sheet.popoverPresentationController?.sourceRect = CGRect(x: 100, y: 300, width: 1, height: 1)
    page.present(sheet, animated: true)
  }
}

final class StampActivity: UIActivity {
  override class var activityCategory: UIActivity.Category { .action }
  override var activityType: UIActivity.ActivityType? { .init("com.tabonx.skyroom.stamp") }
  override var activityTitle: String? { "Stamp" }
  override var activityImage: UIImage? { UIImage(systemName: "seal") }
  override func canPerform(withActivityItems items: [Any]) -> Bool { true }
  override func perform() { activityDidFinish(true) }
}
