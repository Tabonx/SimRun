import Foundation

/// What the Run sheet is set to, and what that would do.
@Observable final class RunChoices {
  enum Profile: Hashable {
    case existing(String?)   // nil: the default one
    case new
  }

  enum Input: Hashable {
    case mac
    case none
    case other(String)   // a file, or as in docs/reference.md
    case chooseFile
  }

  enum Part {
    case arguments, clock, sound, shared
  }

  let title: String
  let isOwn: Bool   // for the own SkyRoom, whose profiles and states are known
  let builds: [SRBuild]
  let profiles: [String]
  let states: [(name: String, title: String)]
  let runtimes = SREnvironment.installedRuntimes()
  let defaultRuntime = SREnvironment.defaultRuntime()
  let cameras: [(input: String, name: String)]
  private(set) var devices: [SRDeviceType] = []
  private(set) var defaultDevice: SRDeviceType?

  var build: SRBuild
  var profile: Profile {
    didSet {
      if case .existing(let name) = profile, profile != oldValue {
        options = RunOptions(of: identifier, profile: name)
      }
    }
  }
  var newName: String
  var data: RunData
  var options: RunOptions {
    didSet {
      if options.runtime != oldValue.runtime {
        readDevices()
      }
    }
  }
  var running: [RunList.Run] = []   // in the SkyRoom that is to have the run
  var openPart: Part?
  var choosesMicrophoneFile = false
  var choosesCameraFile = false
  private var lastDate = Date.now

  private let run: Run

  init(_ run: Run, builds: [SRBuild]) {
    self.run = run
    let identifier = run.build.identifier, own = SREnvironment.normalizedProfile(run.profile)
    title = "\(run.replaces == nil ? "Run" : "Relaunch") \(run.build.name)"
    isOwn = run.socket == nil || run.socket == ownSocket
    let isKnown = builds.contains { $0.path == run.build.path }
    self.builds = isKnown ? builds.map { $0.path == run.build.path ? run.build : $0 } : [run.build] + builds
    SRBuild.name(self.builds)
    let kept = isOwn ? SREnvironment.profiles(forIdentifier: identifier).filter { $0 != "default" } : []
    profiles = kept + (own.map { kept.contains($0) ? [] : [$0] } ?? [])
    states = (isOwn ? SRSavedStates(identifier) : []).map { state in
      let name = state["name"] as! String
      return (name, "\(name) (from \(SRShownProfile(state["profile"] as? String)), \(SRDescribeDate(state["savedAt"] as? Date)))")
    }
    let cameras = SRCameraHost.macCameras().map { (input: "mac:" + $0["id"]!, name: $0["name"]!) }
    self.cameras = cameras.count > 1 ? cameras : []
    build = run.build
    profile = .existing(own)
    newName = SRFreeProfile(identifier)
    data = run.data
    options = run.options ?? RunOptions(of: identifier, profile: own)
    readDevices()
  }

  private var identifier: String { run.build.identifier }
}

// MARK: - What it would do

extension RunChoices {
  /// The run that has the profile already.
  var other: RunList.Run? {
    guard case .existing(let name) = profile else {
      return nil
    }
    return running.first {
      $0.launchID != nil && $0.platform != "macOS" && $0.bundleID == build.app.bundleIdentifier && $0.launchID != run.replaces && SREnvironment.profile($0.profile, isProfile: name)
    }
  }
  var opensOther: Bool { other != nil && data == .asItIs }

  var problem: String? {
    if let line = options.wrongLine {
      return "“\(line)” isn’t NAME=value."
    }
    if let missing = missingRuntime ?? missingDevice {
      return "The app can’t run there: \(missing)."
    }
    guard profile == .new else {
      return nil
    }
    if newName.isEmpty {
      return "The profile needs a name."
    }
    let taken = newName.lowercased() == "default" || FileManager.default.fileExists(atPath: SREnvironment.containerPath(forIdentifier: identifier, profile: newName))
    return SREnvironment.problem(withProfileName: newName) ?? (taken ? "There is such a profile already." : nil)
  }

  var verb: String {
    opensOther ? "Open the Running One" : endsReplaced(in: profile) ? "Relaunch" : "Run"
  }

  private func endsReplaced(in profile: Profile) -> Bool {
    guard run.replaces != nil, case .existing(let name) = profile else {
      return false
    }
    return SREnvironment.profile(name, isProfile: run.profile)
  }

  /// Whether that is done, and not taken back at the question for the data.
  func go(in window: NSWindow?) async -> Bool {
    if opensOther, let launchID = other?.launchID {
      run.open(launchID)
      return true
    }
    return switch profile {
    case .existing(let name): await start(in: name, window)
    case .new: await start(in: newName, window)
    }
  }

  func goInNewProfile(in window: NSWindow?) async -> Bool {
    await start(in: SRFreeProfile(identifier), window)
  }

  private func start(in profile: String?, _ window: NSWindow?) async -> Bool {
    let next = Run(build: build)
    next.profile = profile
    next.options = options
    next.data = data
    next.socket = run.socket
    next.replaces = endsReplaced(in: .existing(profile)) ? run.replaces : nil
    guard await next.startOnceAgreed(in: window) else {
      return false
    }
    if isOwn {
      next.options?.keep(for: identifier, profile: next.profile)
    }
    return true
  }

  func readRunning() async {
    running = await askServer(["action": "list"], at: run.socket ?? ownSocket, timeout: 3, for: RunList.self)?.instances ?? []
  }

  func restoreDefaults() {
    options = RunOptions()
    data = .asItIs
  }
}

// MARK: - The options

extension RunChoices {
  static let clocks = [("2", "2 Times Faster"), ("10", "10 Times Faster"), ("60", "60 Times Faster"), ("0.1", "10 Times Slower"), ("manual", "Only While a Script Runs")]
  static let networks = [("slow", "Slow"), ("offline", "Offline")]
  /// What the app has of the Mac, unless the variable is set.
  static let shared = [
    ("PBOARD_DISABLE", "Clipboard"), ("SANDBOX", "Files"), ("DOCPICKER_DISABLE", "File panels"), ("DRAG_DISABLE", "Drag and drop"),
    ("LOCALE_DISABLE", "Language and region"), ("MOTION_DISABLE", "Motion sensors"),
  ]

  private func readDevices() {
    let runtime = options.runtime == nil ? defaultRuntime : SREnvironment.installedRuntime(withBuild: options.runtime)
    devices = SREnvironment.deviceTypes(for: runtime)
    defaultDevice = SREnvironment.defaultDeviceType(for: runtime)
  }

  var missingRuntime: String? {
    options.runtime.flatMap { build in runtimes.contains { $0.build == build } ? nil : "iOS \(build) (Not Installed)" }
  }
  var missingDevice: String? {
    options.device.flatMap { device in
      devices.contains { $0.identifier == device } ? nil : "\(device.split(separator: ".").last ?? "") (Not on This System)"
    }
  }

  /// Whether the app has what `variable` takes from it.
  func has(_ variable: String) -> Bool { options.variables[variable] == nil }
  func give(_ variable: String, _ gives: Bool) { options.variables[variable] = gives ? nil : "1" }

  var isDated: Bool {
    get { options.variables["CLOCK_DATE"] != nil }
    set {
      lastDate = date
      options.variables["CLOCK_DATE"] = newValue ? String(format: "%.0f", lastDate.timeIntervalSince1970) : nil
    }
  }
  var date: Date {
    get { options.variables["CLOCK_DATE"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } ?? lastDate }
    set {
      lastDate = newValue
      options.variables["CLOCK_DATE"] = String(format: "%.0f", newValue.timeIntervalSince1970)
    }
  }

  static func isFile(_ input: Input) -> Bool {
    if case .other(let value) = input {
      return value != "system" && value != "mac" && !value.hasPrefix("mac:")
    }
    return false
  }

  var microphone: Input {
    get { choosesMicrophoneFile ? .chooseFile : options.variables["AUDIO_INPUT"].map { .other($0) } ?? .mac }
    set { choosesMicrophoneFile = set(newValue, "AUDIO_INPUT") }
  }
  var camera: Input {
    get { choosesCameraFile ? .chooseFile : has("CAMERA_DISABLE") ? options.variables["CAMERA_INPUT"].map { .other($0) } ?? .mac : .none }
    set {
      if newValue != .chooseFile {
        give("CAMERA_DISABLE", newValue != .none)
      }
      choosesCameraFile = set(newValue, "CAMERA_INPUT")
    }
  }

  /// Whether a file is to be chosen for it first.
  private func set(_ input: Input, _ variable: String) -> Bool {
    if input == .chooseFile {
      return true
    }
    if case .other(let value) = input {
      options.variables[variable] = value
    } else {
      options.variables[variable] = nil
    }
    if !Self.isFile(input) {
      options.variables[variable + "_LOOP"] = nil
    }
    return false
  }

  func name(_ input: Input, mac: String) -> String {
    switch input {
    case .mac: return mac
    case .none: return "No Camera"
    case .chooseFile: return "Choose File…"
    case .other("system"): return "What the Mac Plays"
    case .other(let value) where !Self.isFile(input): return cameras.first { $0.input == value }?.name ?? "A Camera That Isn’t Connected"
    case .other(let path):
      let file = URL(filePath: path).lastPathComponent
      return FileManager.default.fileExists(atPath: path) ? file : "\(file) (Missing)"
    }
  }
}

// MARK: - In a few words

extension RunChoices {
  var argumentsSummary: String {
    let count = options.words.count + options.lines.count
    return count > 0 ? "\(count) set" : "none"
  }

  var clockSummary: String {
    let clock = Self.clocks.first { $0.0 == options.variables["CLOCK_RATE"] }?.1.lowercased()
    let network = Self.networks.first { $0.0 == options.variables["NETWORK_CONDITIONS"] }?.1.lowercased()
    return summary([isDated ? SRDescribeDate(date) : nil, clock, network])
  }

  var soundSummary: String {
    let inputs = [microphone, camera].map { $0 == .mac || $0 == .chooseFile ? nil : Self.isFile($0) ? name($0, mac: "") : name($0, mac: "").lowercased() }
    return summary([has("AUDIO_MUTE") ? nil : "muted"] + inputs)
  }

  private func summary(_ set: [String?]) -> String {
    let set = set.compactMap(\.self)
    return set.isEmpty ? "as the Mac" : set.joined(separator: ", ")
  }

  var sharedSummary: String {
    let on = Self.shared.filter { has($0.0) }.map { $0.1.lowercased() }, off = Self.shared.filter { !has($0.0) }.map { $0.1.lowercased() }
    return on.isEmpty ? "nothing" : off.isEmpty ? "everything" : off.count <= 2 ? "all but " + off.joined(separator: " and ") : on.joined(separator: ", ")
  }
}
