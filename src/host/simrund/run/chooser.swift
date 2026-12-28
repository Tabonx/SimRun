import SwiftUI
import UniformTypeIdentifiers

/// The builds that Run App… (⌘N) finds.
@Observable final class BuildList {
  private var apps: [SRApp]?   // nil until they have been read
  var search = "" {
    didSet { selection = shown.first?.path }
  }
  var selection: String?   // a path

  func take(_ apps: [SRApp]?) {
    self.apps = apps
    if selected == nil {
      selection = shown.first?.path
    }
  }

  /// A match in the name comes before one in the checkout or bundle ID.
  var shown: [SRBuild] {
    let builds = (apps ?? []).flatMap(\.builds)
    if search.isEmpty {
      return builds
    }
    let found = builds.filter { "\($0.name) \($0.place) \($0.identifier)".localizedCaseInsensitiveContains(search) }
    let isNamed = { (build: SRBuild) in build.name.range(of: self.search, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    return found.filter(isNamed) + found.filter { !isNamed($0) }
  }
  var selected: SRBuild? { shown.first { $0.path == selection } }

  func move(by step: Int) {
    let shown = shown, row = (shown.firstIndex { $0.path == selection } ?? -1) + step
    selection = shown.isEmpty ? nil : shown[min(max(row, 0), shown.count - 1)].path
  }

  var emptyText: String? {
    if !shown.isEmpty {
      return nil
    }
    return apps == nil ? "Looking for builds…" : !search.isEmpty ? "No matching build" : "No builds yet. Build an app for the iOS Simulator in Xcode, or choose an .app."
  }
}

private struct ChooserView: View {
  @Bindable var builds: BuildList
  let run: () -> Void
  let runWith: () -> Void
  let chooseOther: () -> Void
  let cancel: () -> Void

  var body: some View {
    VStack(spacing: 12) {
      SearchField(text: $builds.search, move: builds.move, run: run, cancel: cancel)
      ScrollViewReader { list in
        List(builds.shown, id: \.path, selection: $builds.selection) { BuildRow(build: $0).listRowSeparator(.hidden) }
          .listStyle(.bordered)
          .contextMenu(forSelectionType: String.self) { _ in
          } primaryAction: { _ in
            run()
          }
          .onChange(of: builds.selection) { list.scrollTo(builds.selection) }
      }
      .frame(height: 260)
      .accessibilityLabel("Builds")
      .overlay {
        if let text = builds.emptyText {
          Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(width: 360)
        }
      }
      HStack {
        Button("Choose Other…", action: chooseOther)
        Spacer()
        Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
        Button("Run With…", action: runWith).disabled(builds.selected == nil)
        Button("Run", action: run).keyboardShortcut(.defaultAction).disabled(builds.selected == nil)
      }
    }
    .frame(width: 480)
    .padding(20)
  }
}

private struct BuildRow: View {
  let build: SRBuild

  var body: some View {
    HStack {
      Image(nsImage: build.app.icon).resizable().frame(width: 28, height: 28)
      VStack(alignment: .leading, spacing: 1) {
        Text(build.name)
        Text([build.place, SRDescribeDate(build.built), build.configuration].compactMap(\.self).joined(separator: " · "))
          .font(.subheadline).foregroundStyle(.secondary)
      }
      .lineLimit(1)
      .truncationMode(.middle)
    }
    .frame(height: 32)
    .help(build.path)
  }
}

/// Has the focus from the start; the arrows move in the list below it meanwhile.
private struct SearchField: NSViewRepresentable {
  final class Field: NSSearchField {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.initialFirstResponder = self
    }
  }

  final class Coordinator: NSObject, NSSearchFieldDelegate {
    var field: SearchField

    init(_ field: SearchField) {
      self.field = field
    }

    func controlTextDidChange(_ notification: Notification) {
      field.text = (notification.object as! NSSearchField).stringValue
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      switch command {
      case #selector(NSResponder.moveDown): field.move(1)
      case #selector(NSResponder.moveUp): field.move(-1)
      case #selector(NSResponder.cancelOperation): field.cancel()
      case #selector(NSResponder.insertNewline): field.run()
      default: return false
      }
      return true
    }
  }

  @Binding var text: String
  let move: (Int) -> Void
  let run: () -> Void
  let cancel: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> Field {
    let field = Field()
    field.placeholderString = "App or checkout"
    field.delegate = context.coordinator
    return field
  }

  func updateNSView(_ field: Field, context: Context) {
    context.coordinator.field = self
  }
}

/// Run App… (⌘N): type a few letters of an app's name, and Return runs its newest build.
@objc(SRRunChooser) final class Chooser: NSObject {
  private let apps: SRApps
  private let choose: (SRBuild, Bool) -> Void
  private var builds = BuildList()
  private var window: NSWindow?   // while it is open

  /// `choose`: the build, and whether its Run sheet is to open first.
  @objc init(apps: SRApps, choose: @escaping (SRBuild, Bool) -> Void) {
    self.apps = apps
    self.choose = choose
  }

  @objc func show(on parent: NSWindow) {
    guard parent.attachedSheet == nil else {
      return
    }
    builds = BuildList()
    refresh()
    let view = ChooserView(builds: builds) { [unowned self] in
      choose(with: false)
    } runWith: { [unowned self] in
      choose(with: true)
    } chooseOther: { [unowned self] in
      chooseOther()
    } cancel: { [unowned self] in
      close()
    }
    let window = NSWindow(contentViewController: NSHostingController(rootView: view))
    window.styleMask = .titled
    window.title = "Run App"
    window.preventsApplicationTerminationWhenModal = false
    self.window = window
    parent.beginSheet(window)
  }

  /// The apps have changed.
  @objc func refresh() {
    builds.take(apps.all)
  }

  private func close() {
    guard let window else {
      return
    }
    window.sheetParent?.endSheet(window)
    self.window = nil
  }

  private func choose(with: Bool) {
    if let build = builds.selected {
      close()
      choose(build, with)
    }
  }

  private func chooseOther() {
    guard let window else {
      return
    }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.message = "Choose an app built for the iOS Simulator, or for a device."
    panel.beginSheetModal(for: window) { [self] response in
      guard response == .OK, let path = panel.url?.path else {
        return
      }
      panel.orderOut(nil)
      if let problem = SRAppInfo.problemWithApp(atPath: path) {
        SRAlert("\((path as NSString).lastPathComponent) can’t run", problem).beginSheetModal(for: window)
        return
      }
      close()
      choose(SRBuild(atPath: path), false)
    }
  }
}
