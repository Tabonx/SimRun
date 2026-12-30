import AppKit

/// What the app finds in its profile.
enum RunData: Hashable {
  case asItIs
  case none
  case state(String)
}

/// A run that a person starts from the interface: the SkyRoom that is to have it does the work, over its socket.
@objc(SRRun) final class Run: NSObject {
  @objc let build: SRBuild
  @objc var profile: String?   // nil: the default one
  var options: RunOptions?   // nil: those kept for the profile
  var data = RunData.asItIs
  @objc var replaces: String?   // the launch whose window it takes over
  @objc var socket: String?   // of the SkyRoom that is to have it, nil: the own one
  private var ends: [String] = []   // the runs that the person let end for it: of no others

  @objc init(build: SRBuild) {
    self.build = build
  }

  /// Says it if that fails.
  @objc func start() {
    SRInterface.shared.busy += 1
    guard SREnvironment.runtimeRoot() != nil else {
      SRInterface.shared.sayNoRuntime()
      finish()
      return
    }
    yieldFocus()
    let options = options ?? RunOptions(of: build.identifier, profile: profile)
    self.options = options
    Task {
      await launch(options)
      finish()
    }
  }

  /// Starts it once the person has agreed to what data goes: that of a profile that has some and is to have other.
  func startOnceAgreed(in window: NSWindow?) async -> Bool {
    if data != .asItIs {
      let question = SRDataQuestion()
      question.identifier = build.identifier
      question.name = build.name
      question.profile = profile
      question.state = state
      question.socket = skyroomd_is_served(server) != 0 ? server : nil
      question.offersNewProfile = replaces == nil
      question.stands = { window?.isVisible ?? true }
      let answer = await withCheckedContinuation { continuation in
        question.ask(on: window) { continuation.resume(returning: $0) }
      }
      ends = question.ends
      switch answer {
      case .replace:
        break
      case .newProfile:
        options = options ?? RunOptions(of: build.identifier, profile: profile)
        profile = SRFreeProfile(build.identifier)
        data = state == nil ? .asItIs : data
      default:
        return false
      }
    }
    start()
    return true
  }

  /// Shows the window of the run that has the profile.
  func open(_ launchID: String) {
    SRInterface.shared.busy += 1
    yieldFocus()
    Task {
      await show(launchID, or: "The run has ended.")
      finish()
    }
  }

  private var server: String { socket ?? ownSocket }
  private var state: String? {
    if case .state(let name) = data {
      return name
    }
    return nil
  }

  private func yieldFocus() {
    NSApp.yieldActivation(toApplicationWithBundleIdentifier: SRAppID() + ".server")
  }

  private func finish() {
    SRInterface.shared.busy -= 1
    SRInterface.shared.settle()
  }

  private func launch(_ options: RunOptions) async {
    if socket == nil, let problem = await startOwnServer() {
      fail(problem)
      return
    }
    let patience: TimeInterval = 24 * 3600   // a first launch can take minutes, and a person can quit it
    var request: [String: any Sendable] = [
      "action": "run", "detach": true, "argv": [build.path] + options.words, "env": SREnvironment.processEnvironment(),
      "variables": options.variables.merging(options.lines) { $1 }, "owner": SR_OWN, "timeout": patience,
    ]
    request["profile"] = profile
    request["runtime"] = options.runtime
    request["device"] = options.device
    request["insert"] = ProcessInfo.processInfo.environment["SIMAPP_EXTRA_INSERT"]
    request["replaces"] = replaces
    if data != .asItIs {
      var given: [String: any Sendable] = ["ends": ends]
      given["state"] = state
      request["data"] = given
    }
    let reply = await askServer(request, at: server, timeout: patience, for: ServerReply.self) ?? ServerReply(error: "SkyRoom’s answer can’t be read.", code: "no_answer")
    let problem = reply.error ?? ""
    switch reply.code {
    case "already_running" where data != .asItIs:
      fail("Another run has started in this profile in the meantime. Nothing was changed.")
    case "already_running":
      await showTheOther(or: problem)
    case "app_exited":
      let wasQuit = reply.exit?.reason?.hasPrefix("was quit") ?? false
      await show(reply.launchID ?? "", or: wasQuit ? nil : problem)
    case let code:
      if let replaces, reply.shown == true {
        await show(replaces, or: problem)
      } else if code != nil {
        fail(problem)
      }
    }
  }

  private func showTheOther(or problem: String) async {
    let list = await askServer(["action": "list"], at: server, for: RunList.self)
    let other = list?.instances?.first { $0.app == build.path && SREnvironment.profile($0.profile, isProfile: profile) }
    if let launchID = other?.launchID {
      await show(launchID, or: problem)
    } else {
      SRInterface.shared.run(with: self)
    }
  }

  /// Its window says more than an alert, also the one that a crash has left.
  private func show(_ launchID: String, or problem: String?) async {
    let reply = await askServer(["action": "front", "instance": launchID, "owner": SR_OWN], at: server, for: ServerReply.self)
    if let problem, reply == nil || reply?.error != nil {
      fail(problem)
    }
  }

  private func fail(_ problem: String) {
    let alert = SRAlert("\(build.name) can’t run", problem)
    alert.addButton(withTitle: "OK")
    if replaces == nil {
      alert.addButton(withTitle: "Run With…")
    }
    NSApp.activate()
    if alert.runModal() == .alertSecondButtonReturn {
      SRInterface.shared.run(with: self)
    }
  }
}

// What the page of an app (hub/apppage.m) asks for.
extension Run {
  @objc func use(state: String) {
    data = .state(state)
  }

  @objc nonisolated static func deviceName(for app: String) -> String? {
    let options = RunOptions(of: app, profile: nil)
    let runtime = options.runtime == nil ? SREnvironment.defaultRuntime() : SREnvironment.installedRuntime(withBuild: options.runtime)
    let device = options.device == nil ? SREnvironment.defaultDeviceType(for: runtime) : SREnvironment.deviceType(withIdentifier: options.device, runtime: runtime)
    return device?.name
  }

  @objc static func forgetOptions(of app: String, profile: String) {
    RunOptions.forget(app, profile: profile)
  }

  @objc static func askOwnServer(_ request: [String: any Sendable], then done: @escaping (String?) -> Void) {
    Task {
      done(await SkyRoom.askOwnServer(request, timeout: 300).error)
    }
  }
}
