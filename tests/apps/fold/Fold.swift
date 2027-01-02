import UIKit

@main class AppDelegate: UIResponder, UIApplicationDelegate {
  func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                   options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
    configuration.delegateClass = SceneDelegate.self
    return configuration
  }
}

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    window = UIWindow(windowScene: scene as! UIWindowScene)
    window?.rootViewController = FoldController()
    window?.makeKeyAndVisible()
  }
}

func name(_ sizeClass: UIUserInterfaceSizeClass) -> String { sizeClass == .compact ? "compact" : "regular" }

func text(_ rect: CGRect) -> String {
  [rect.minX, rect.minY, rect.width, rect.height].map { "\(Int($0.rounded()))" }.joined(separator: " ")
}

class FoldController: UIViewController {
  let facts = UILabel(), events = UILabel(), field = UITextField()
  var covers: [UIView] = []
  var hinge: UIHinge?
  var angle: Int { Int(((hinge?.angle ?? 0) * 180 / .pi).rounded()) }
  var folds = false
  override var prefersStatusBarHidden: Bool { ProcessInfo.processInfo.arguments.contains("--no-status-bar") }

  override func viewDidLoad() {
    view.backgroundColor = .systemBackground
    facts.numberOfLines = 0
    facts.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
    facts.accessibilityIdentifier = "facts"
    view.addSubview(facts)
    view.addInteraction(UIHingeInteraction { [weak self] _, update in
      guard let self else { return }
      hinge = update.hinge
      view.setNeedsLayout()
      note("hinge \(angle)")
    })
    registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: FoldController, _) in
      self.note(name(self.traitCollection.horizontalSizeClass))
    }
    events.numberOfLines = 0
    events.accessibilityIdentifier = "events"
    field.placeholder = "Name"
    field.borderStyle = .roundedRect
    field.autocapitalizationType = .none
    field.autocorrectionType = .no
    let sheet = UIAction(title: "Sheet") { [weak self] _ in
      let sheet = UIViewController()
      sheet.view.backgroundColor = .systemYellow
      self?.present(sheet, animated: true)
    }
    let alert = UIAction(title: "Alert") { [weak self] _ in
      let alert = UIAlertController(title: "Fold it", message: nil, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "OK", style: .default))
      self?.present(alert, animated: true)
    }
    let controls = UIStackView(arrangedSubviews: [field, UIButton(primaryAction: sheet), UIButton(primaryAction: alert), events])
    controls.axis = .vertical
    controls.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(controls)
    NSLayoutConstraint.activate([
      controls.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
      controls.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      controls.widthAnchor.constraint(equalToConstant: 200),
    ])
  }

  func note(_ event: String) {
    events.text = [events.text, event].compactMap { $0 }.joined(separator: ", ")
  }

  override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
    super.viewWillTransition(to: size, with: coordinator)
    note("\(Int(size.width)) wide")
  }

  override func viewDidLayoutSubviews() {
    guard let scene = view.window?.windowScene else { return }
    let status = switch hinge?.status {
      case .closed: "closed"
      case .partiallyOpen: "partially open"
      case .fullyOpen: "fully open"
      default: "unknown"
    }
    let safe = view.safeAreaInsets
    var lines = ["scene \(text(scene.effectiveGeometry.coordinateSpace.bounds))",
                 "main screen \(text(UIScreen.main.bounds))",
                 "screens \(UIScreen.screens.count)",
                 "classes \(name(traitCollection.horizontalSizeClass)) \(name(traitCollection.verticalSizeClass))",
                 "safe area \(text(CGRect(x: safe.top, y: safe.left, width: safe.bottom, height: safe.right)))",
                 "status bar \(text(scene.statusBarManager!.statusBarFrame))",
                 "hinge \(status) \(angle)"]
    covers.forEach { $0.removeFromSuperview() }
    covers = []
    for (kind, name, color) in [(UIView.ReservedRegion.Kind.occlusion, "covered", UIColor.systemRed), (.division, "fold", .systemBlue)] {
      for region in view.reservedRegions(kind: kind, options: .includeInactive) {
        lines.append("\(name) \(text(region.frame))\(region.isActive ? "" : " inactive")")
        let cover = UIView(frame: region.frame)
        cover.backgroundColor = color.withAlphaComponent(region.isActive ? 0.35 : 0.1)
        cover.isUserInteractionEnabled = false
        covers.append(cover)
        view.addSubview(cover)
        if kind == .division, region.isActive != folds {
          folds = region.isActive
          note(folds ? "folds" : "flat")
        }
      }
    }
    facts.text = lines.joined(separator: "\n")
    facts.frame = CGRect(origin: CGPoint(x: safe.left + 20, y: safe.top + 20), size: facts.sizeThatFits(CGSize(width: 320, height: 600)))
  }
}
