import SwiftUI
import UniformTypeIdentifiers

/// Which build runs, where and how.
struct RunForm: View {
  @Bindable var choices: RunChoices
  let go: () -> Void
  let goInNewProfile: () -> Void
  let cancel: () -> Void
  @FocusState private var namesProfile: Bool

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section {
          place
        } header: {
          Text(choices.title).font(.headline)
        } footer: {
          note
        }
        Section {
          part(.arguments, "Arguments and environment", choices.argumentsSummary) { arguments }
          part(.clock, "Date, clock and network", choices.clockSummary) { clock }
          part(.sound, "Sound, microphone, camera", choices.soundSummary) { sound }
          part(.shared, "Shared with the Mac", choices.sharedSummary) { shared }
        }
      }
      .formStyle(.grouped)
      .scrollDisabled(true)
      buttons
    }
    .frame(width: 500)
    .fixedSize()
  }

  // MARK: Where

  @ViewBuilder private var place: some View {
    Picker("Build", selection: $choices.build) {
      ForEach(choices.builds, id: \.path) { build in
        Text([build.place, SRDescribeDate(build.built), build.configuration].compactMap(\.self).joined(separator: " · ")).tag(build).help(build.path)
      }
    }
    .help(choices.build.path)
    Picker("Profile", selection: $choices.profile) {
      Text("Default").tag(RunChoices.Profile.existing(nil))
      ForEach(choices.profiles, id: \.self) { Text($0).tag(RunChoices.Profile.existing($0)) }
      Divider()
      Text("New Profile…").tag(RunChoices.Profile.new)
    }
    .disabled(!choices.isOwn)
    .onChange(of: choices.profile) { namesProfile = choices.profile == .new }
    if choices.profile == .new {
      TextField("Name", text: $choices.newName).focused($namesProfile)
    }
    Picker("Device", selection: $choices.options.device) {
      Text(choices.defaultDevice.map { "\($0.name) (Default)" } ?? "Default").tag(String?.none)
      ForEach(choices.devices, id: \.identifier) { Text($0.name).tag(Optional($0.identifier)) }
      if let missing = choices.missingDevice {
        Text(missing).tag(choices.options.device)
      }
    }
    Picker("System", selection: $choices.options.runtime) {
      Text(choices.defaultRuntime.map { "\($0.name) (Default)" } ?? "None Installed").tag(String?.none)
      ForEach(choices.runtimes, id: \.build) { Text($0.name).tag(Optional($0.build)) }
      if let missing = choices.missingRuntime {
        Text(missing).tag(choices.options.runtime)
      }
    }
    Picker("Start with", selection: $choices.data) {
      Text("Data As It Is").tag(RunData.asItIs)
      Text("No Data").tag(RunData.none)
      ForEach(choices.states, id: \.name) { Text($0.title).tag(RunData.state($0.name)) }
    }
    .disabled(!choices.isOwn)
  }

  @ViewBuilder private var note: some View {
    if let problem = choices.problem {
      Text(problem).foregroundStyle(.red)
    }
    if choices.opensOther {
      if choices.problem == nil {
        Text("The app runs in this profile already. A profile has one run at a time.")
      }
      Button("Run in a New Profile", action: goInNewProfile).disabled(choices.problem != nil || !choices.isOwn)
    }
  }

  // MARK: How

  private func part(_ part: RunChoices.Part, _ title: String, _ summary: String, @ViewBuilder content: @escaping () -> some View) -> some View {
    DisclosureGroup(isExpanded: Binding { choices.openPart == part } set: { choices.openPart = $0 ? part : nil }, content: content) {
      HStack {
        Text(title)
        Spacer()
        Text(summary).lineLimit(1).foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder private var arguments: some View {
    LabeledContent("Arguments") {
      CodeField(label: "Arguments", text: $choices.options.arguments).frame(height: 26)
    }
    LabeledContent {
      CodeField(label: "Environment", text: $choices.options.environment).frame(height: 58)
    } label: {
      Text("Environment")
      Text("One NAME=value on each line.")
    }
  }

  @ViewBuilder private var clock: some View {
    LabeledContent("Date") {
      Toggle("Start on", isOn: $choices.isDated).toggleStyle(.checkbox)
      DatePicker("Start date", selection: $choices.date).labelsHidden().disabled(!choices.isDated)
    }
    variable("Clock", "CLOCK_RATE", RunChoices.clocks)
    variable("Network", "NETWORK_CONDITIONS", RunChoices.networks)
  }

  private func variable(_ title: String, _ variable: String, _ values: [(String, String)]) -> some View {
    Picker(title, selection: $choices.options.variables[variable]) {
      Text("As the Mac").tag(String?.none)
      ForEach(values, id: \.0) { Text($0.1).tag(Optional($0.0)) }
    }
  }

  @ViewBuilder private var sound: some View {
    toggle("AUDIO_MUTE", "Play its sound")
    Picker("Microphone", selection: $choices.microphone) {
      input(.mac)
      input(.other("system"))
      Divider()
      file(choices.microphone)
    }
    .fileImporter(isPresented: $choices.choosesMicrophoneFile, allowedContentTypes: [.audio]) { choose($0, \.microphone) }
    .fileDialogMessage("The app records this sound, from its start each time.")
    .fileDialogDefaultDirectory(folder("AUDIO_INPUT"))
    loop("AUDIO_INPUT", choices.microphone)
    Picker("Camera", selection: $choices.camera) {
      input(.mac, mac: "The Mac’s Camera")
      ForEach(choices.cameras, id: \.input) { Text($0.name).tag(RunChoices.Input.other($0.input)) }
      if case .other(let value) = choices.camera, !RunChoices.isFile(choices.camera), !choices.cameras.contains(where: { $0.input == value }) {
        input(choices.camera)
      }
      Divider()
      file(choices.camera)
      input(.none)
    }
    .fileImporter(isPresented: $choices.choosesCameraFile, allowedContentTypes: [.image, .movie]) { choose($0, \.camera) }
    .fileDialogMessage("The app’s camera sees this picture or video.")
    .fileDialogDefaultDirectory(folder("CAMERA_INPUT"))
    loop("CAMERA_INPUT", choices.camera)
  }

  private func input(_ input: RunChoices.Input, mac: String = "The Mac’s Microphone") -> some View {
    Text(choices.name(input, mac: mac)).tag(input)
  }

  @ViewBuilder private func file(_ chosen: RunChoices.Input) -> some View {
    if RunChoices.isFile(chosen) {
      input(chosen)
    }
    input(.chooseFile)
  }

  private func choose(_ result: Result<URL, any Error>, _ input: ReferenceWritableKeyPath<RunChoices, RunChoices.Input>) {
    if case .success(let file) = result {
      choices[keyPath: input] = .other(file.path(percentEncoded: false))
    }
  }

  private func folder(_ variable: String) -> URL? {
    guard let value = choices.options.variables[variable], RunChoices.isFile(.other(value)) else {
      return nil
    }
    return URL(filePath: value).deletingLastPathComponent()
  }

  private func loop(_ variable: String, _ input: RunChoices.Input) -> some View {
    Toggle("Play the file over and over", isOn: Binding { !choices.has(variable + "_LOOP") } set: { choices.give(variable + "_LOOP", !$0) })
      .disabled(!RunChoices.isFile(input))
  }

  private var shared: some View {
    ForEach(RunChoices.shared, id: \.0) { toggle($0.0, $0.1) }
  }

  private func toggle(_ variable: String, _ title: String) -> some View {
    Toggle(title, isOn: Binding { choices.has(variable) } set: { choices.give(variable, $0) })
  }

  private var buttons: some View {
    HStack {
      Button("Restore Defaults", action: choices.restoreDefaults)
      Spacer()
      Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
      Button(choices.verb, action: go).keyboardShortcut(.defaultAction).disabled(choices.problem != nil && !choices.opensOther)
    }
    .padding([.horizontal, .bottom], 20)
  }
}

/// Plain text in lines: Return starts one, Tab goes to the next field, and no quote or dash is replaced.
private struct CodeField: NSViewRepresentable {
  final class TextView: NSTextView {
    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(nil) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(nil) }
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var text: Binding<String>

    init(_ text: Binding<String>) {
      self.text = text
    }

    func textDidChange(_ notification: Notification) {
      text.wrappedValue = (notification.object as! NSTextView).string
    }
  }

  let label: String
  @Binding var text: String

  func makeCoordinator() -> Coordinator { Coordinator($text) }

  func makeNSView(context: Context) -> NSScrollView {
    let view = TextView()
    view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    view.isRichText = false
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.isAutomaticSpellingCorrectionEnabled = false
    view.textContainerInset = NSSize(width: 0, height: 4)
    view.autoresizingMask = .width
    view.allowsUndo = true
    view.delegate = context.coordinator
    view.setAccessibilityLabel(label)
    let scroll = NSScrollView()
    scroll.documentView = view
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.text = $text
    let view = scroll.documentView as! NSTextView
    if view.string != text {
      view.string = text
    }
  }
}

@objc(SRRunSheet) final class RunSheet: NSObject, NSWindowDelegate {
  private static var shown: Set<RunSheet> = []
  let choices: RunChoices
  private var isStarting = false
  let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)

  /// On `parent`, or in a window of its own. `builds`: what can be chosen instead of the run's.
  @objc static func show(_ run: Run, builds: [SRBuild], on parent: NSWindow?) {
    let sheet = RunSheet(run, builds: builds)
    shown.insert(sheet)
    if let parent {
      parent.beginSheet(sheet.window)
    } else {
      sheet.window.center()
      SROpenWindow(sheet.window, true)
    }
    Task { await sheet.choices.readRunning() }
  }

  init(_ run: Run, builds: [SRBuild]) {
    choices = RunChoices(run, builds: builds)
    super.init()
    window.title = choices.title
    window.titleVisibility = .hidden
    window.isReleasedWhenClosed = false
    window.preventsApplicationTerminationWhenModal = false
    window.delegate = self
    let form = RunForm(choices: choices) { [unowned self] in
      closeOnce { await self.choices.go(in: self.window) }
    } goInNewProfile: { [unowned self] in
      closeOnce { await self.choices.goInNewProfile(in: self.window) }
    } cancel: { [unowned self] in
      close()
    }
    let content = NSHostingController(rootView: form)
    content.sizingOptions = .preferredContentSize
    window.contentViewController = content
    window.setContentSize(content.view.fittingSize)
  }

  func windowDidBecomeKey(_ notification: Notification) {
    Task { await choices.readRunning() }
  }

  func windowWillClose(_ notification: Notification) {
    Self.shown.remove(self)
  }

  private func closeOnce(_ done: @escaping () async -> Bool) {
    guard !isStarting else {
      return
    }
    isStarting = true
    Task {
      if await done() {
        close()
      }
      isStarting = false
    }
  }

  private func close() {
    guard let parent = window.sheetParent else {
      window.close()
      return
    }
    parent.endSheet(window)
    window.orderOut(nil)
    Self.shown.remove(self)
  }
}
