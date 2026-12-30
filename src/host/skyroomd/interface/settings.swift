import SwiftUI

private let appName = SRAppName()

struct SettingsView: View {
  @AppStorage(SRMenuBarKey, store: SRDefaults()) private var menuBarItem = true
  @AppStorage(SRWelcomedKey, store: SRDefaults()) private var welcomed = false
  @AppStorage(SRQuitUnusedKey, store: SRDefaults()) private var quitsUnused = true
  @State private var opensAtLogin = SRLoginItem.on
  @State private var chosenBuild: String? = SREnvironment.preferredRuntimeBuild
  @State private var runtimeInUse: String?

  private let runtimes = SREnvironment.installedRuntimes()
  private let newest = SREnvironment.newestRuntime()

  var body: some View {
    Form {
      Section {
        Toggle("Show \(appName) in the menu bar", isOn: Binding { inMenuBar } set: { showInMenuBar($0) })
        Toggle("Open at login", isOn: Binding { opensAtLogin } set: { openAtLogin($0) })
          .disabled(!inMenuBar)   // nothing would show that it has opened
        Toggle("Quit runs that nobody has used for 30 minutes", isOn: $quitsUnused)
      }
      Section {
        Picker("Default iOS", selection: $chosenBuild) {
          Text(newest.map { "Newest, \($0.name)" } ?? "Newest").tag(String?.none)
          Divider()
          ForEach(runtimes, id: \.build) { Text($0.name).tag(Optional($0.build)) }
          if let chosenBuild, chosen == nil {
            Text("\(chosenBuild) (not installed)").tag(Optional(chosenBuild))
          }
        }
        .onChange(of: chosenBuild) { SREnvironment.preferredRuntimeBuild = chosenBuild }
      } footer: {
        if let runtimeInUse, let chosen, runtimeInUse != chosen.name {
          Text("Until its server restarts, SkyRoom uses \(runtimeInUse).")
        }
      }
    }
    .formStyle(.grouped)
    .scrollDisabled(true)
    .frame(width: 440)
    .fixedSize()
    .task {
      while !Task.isCancelled {
        runtimeInUse = await askServer(["action": "status"], for: ServerStatus.self)?.runtime
        try? await Task.sleep(for: .seconds(2))
      }
    }
  }

  private var inMenuBar: Bool { menuBarItem && welcomed }
  private var chosen: SRRuntime? { chosenBuild == nil ? newest : runtimes.first { $0.build == chosenBuild } }

  private func showInMenuBar(_ shown: Bool) {
    menuBarItem = shown
    welcomed = true
    if !shown {
      openAtLogin(false)
    }
    SRInterface.shared.settingsChanged()
  }

  private func openAtLogin(_ on: Bool) {
    SRLoginItem.on = on
    opensAtLogin = SRLoginItem.on
  }
}

@objc(SRSettings) final class SettingsWindow: NSObject, NSWindowDelegate {
  @objc static let shared = SettingsWindow()
  private let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)

  override init() {
    super.init()
    window.title = "Settings"
    window.isReleasedWhenClosed = false
    window.delegate = self
  }

  @objc func show() {
    SREnvironment.reloadInstalledRuntimes()
    let settings = NSHostingController(rootView: SettingsView())
    let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
    window.contentViewController = settings
    window.setContentSize(settings.view.fittingSize)
    if window.isVisible {
      window.setFrameTopLeftPoint(topLeft)
    } else {
      window.center()
    }
    SROpenWindow(window, true)
  }

  func windowWillClose(_ notification: Notification) {
    window.contentViewController = nil
  }

  /// The first launch.
  @objc(welcomeIn:) static func welcome(in window: NSWindow) {
    guard window.attachedSheet == nil else {
      return
    }
    let menuBar = NSButton(checkboxWithTitle: "Keep \(appName) in the menu bar", target: nil, action: nil)
    let login = NSButton(checkboxWithTitle: "Open at login", target: nil, action: nil)
    let checks = NSStackView(views: [menuBar, login])
    checks.orientation = .vertical
    checks.alignment = .leading
    menuBar.state = .on
    login.state = .on
    checks.frame.size = checks.fittingSize
    let alert = SRAlert("Welcome to \(appName)", "It runs your apps in Mac windows and shows what agents run.")
    alert.accessoryView = checks
    alert.addButton(withTitle: "Continue")
    alert.beginSheetModal(for: window) { response in
      guard response == .alertFirstButtonReturn else {
        return
      }
      SRDefaults().set(menuBar.state == .on, forKey: SRMenuBarKey)
      SRDefaults().set(true, forKey: SRWelcomedKey)
      SRLoginItem.on = login.state == .on && menuBar.state == .on
      SRInterface.shared.settingsChanged()
    }
  }
}
