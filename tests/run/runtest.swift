// What the Run sheet and Run App… offer and keep (src/host/skyroomd/run/), without a window. It is compiled into the interface's module.
import AppKit

private func expect<T: Equatable>(_ found: T, _ expected: T, _ what: String = "", line: Int = #line) {
  if found != expected {
    print("FAIL runtest.swift:\(line) \(what): \(found), not \(expected)")
    exit(1)
  }
}

@main struct RunTest {
  static let build = SRBuild(atPath: CommandLine.arguments[1])

  static func main() async {
    options()
    keptOptions()
    verbs()
    newBuild()
    problems()
    inputs()
    await dataStaysUntilAgreed()
    foundBuilds()
  }

  static func options() {
    var options = RunOptions()
    expect(options.words.count + options.lines.count, 0)
    options.arguments = #"-a "two words" it\'s '' 'a\b' é"# + "\n--end\\"
    expect(options.words, ["-a", "two words", "it's", "", #"a\b"#, "é", #"--end\"#])
    options.environment = "A=1\n\n B=x=y \nA=2"
    expect(options.lines, ["A": "2", "B": "x=y"])
    expect(options.wrongLine, nil)
    options.environment = "A=1\n=2\n"
    expect(options.wrongLine, "=2")
  }

  static func keptOptions() {
    let app = "dev.test"
    SRDefaults().set([app: ["default": ["arguments": "-a", "environment": "A=1", "variables": ["SANDBOX": "1"], "device": "x", "runtime": 1]]], forKey: "SRRunOptions")
    defer { SRDefaults().removeObject(forKey: "SRRunOptions") }
    let kept = RunOptions(of: app, profile: nil)
    expect(kept, RunOptions(device: "x", arguments: "-a", environment: "A=1", variables: ["SANDBOX": "1"]), "those of an earlier version")
    expect(RunOptions(of: app, profile: "dark"), kept, "a profile without options starts with those of Default")
    RunOptions().keep(for: app, profile: "dark")
    expect(RunOptions(of: app, profile: "dark"), RunOptions(), "restored defaults stay")
    expect(RunOptions(of: app, profile: nil), kept)
    RunOptions.forget(app, profile: "dark")
    expect(RunOptions(of: app, profile: "dark"), kept)
    RunOptions.forget(app, profile: nil)
    expect(RunOptions(of: app, profile: nil), RunOptions())
  }

  static func choices(_ change: (Run) -> Void = { _ in }) -> RunChoices {
    let run = Run(build: build)
    change(run)
    let choices = RunChoices(run, builds: [])
    choices.running = [RunList.Run(launchID: "mine", bundleID: build.app.bundleIdentifier), RunList.Run(launchID: "other", bundleID: "dev.other", profile: "dark")]
    return choices
  }

  static func verbs() {
    SREnvironment.createContainer(forIdentifier: build.identifier, profile: "dark")
    let used = choices()
    expect(used.verb, "Open the Running One")
    used.data = .none
    expect(used.verb, "Run", "other data ends the run there")
    used.data = .asItIs
    used.profile = .existing("dark")
    expect(used.verb, "Run", "another app's run")

    let replacing = choices { $0.replaces = "mine" }
    expect(replacing.title, "Relaunch \(build.name)")
    expect(replacing.verb, "Relaunch", "the run that is replaced doesn't hold its profile")
    replacing.profile = .new
    expect(replacing.verb, "Run")
    expect(RunSheet(Run(build: build), builds: []).window.preventsApplicationTerminationWhenModal, false, "Quit works while the sheet is open")
    expect(choices { $0.profile = "default" }.profile, .existing(nil))
    expect(choices { $0.socket = "/another"; $0.profile = "light" }.profiles, ["light"], "the profiles of another SkyRoom aren't known")
  }

  static func newBuild() {
    let known = SRBuild(atPath: build.path), other = SRBuild(atPath: "/Other.app"), new = SRBuild(atPath: build.path)
    known.setValue(Date.distantPast, forKey: "built")
    known.place = "notes, main"
    known.setValue("notes, main\n/notes", forKey: "checkoutKey")
    new.setValue("notes, feature\n/notes", forKey: "checkoutKey")
    let choices = RunChoices(Run(build: new), builds: [other, known])
    expect(choices.builds.map(\.path), ["/Other.app", build.path], "built again since the builds were read")
    expect(choices.builds.last?.built, build.built)
    expect(choices.builds.last?.place, "notes, feature", "on another branch")
    expect(choices.build, choices.builds.last)
  }

  static func problems() {
    let new = choices()
    new.profile = .new
    expect(new.problem, nil)
    for (name, problem) in ["": "The profile needs a name.", "DARK": "There is such a profile already.", "Default": "There is such a profile already."] {
      new.newName = name
      expect(new.problem, problem)
    }
    new.newName = "a/b"
    expect(new.problem?.hasPrefix("Invalid profile name"), true)
    new.options.environment = "A"
    expect(new.problem, "“A” isn’t NAME=value.")
    expect(choices { $0.options = RunOptions(device: "com.example.iPhone-1") }.problem, "The app can’t run there: iPhone-1 (Not on This System).")
    expect(choices { $0.options = RunOptions(runtime: "1A1") }.problem, "The app can’t run there: iOS 1A1 (Not Installed).")
  }

  static func inputs() {
    let choices = choices()
    choices.camera = .other("/x/Film.mov")
    choices.give("CAMERA_INPUT_LOOP", false)
    choices.camera = .chooseFile
    expect(choices.choosesCameraFile, true)
    choices.choosesCameraFile = false
    expect(choices.camera, .other("/x/Film.mov"), "a cancelled panel changes nothing")
    expect(choices.soundSummary, "Film.mov (Missing)")
    choices.camera = .none
    expect(choices.options.variables, ["CAMERA_DISABLE": "1"])
    choices.microphone = .other("system")
    choices.give("AUDIO_MUTE", false)
    expect(choices.soundSummary, "muted, what the mac plays, no camera")
    choices.camera = .mac
    expect(choices.options.variables, ["AUDIO_INPUT": "system", "AUDIO_MUTE": "1"])
    choices.date = Date(timeIntervalSince1970: 1_769_851_800)
    choices.isDated = false
    choices.isDated = true
    expect(choices.options.variables["CLOCK_DATE"], "1769851800")
    choices.give("SANDBOX", false)
    choices.give("DRAG_DISABLE", false)
    expect(choices.sharedSummary, "all but files and drag and drop")
    choices.restoreDefaults()
    expect([choices.argumentsSummary, choices.clockSummary, choices.soundSummary, choices.sharedSummary], ["none", "as the Mac", "as the Mac", "everything"])
  }

  static func dataStaysUntilAgreed() async {
    let choices = choices()
    choices.data = .none
    choices.profile = .existing("dark")
    choices.options.arguments = "-a"
    expect(await choices.go(in: NSWindow()), false, "a sheet that has gone can't agree")
    expect(RunOptions(of: build.identifier, profile: "dark").arguments, "")
  }

  static func app(_ name: String, _ builds: [SRBuild] = []) -> SRApp {
    let app = SRApp(named: name, identifier: build.identifier)
    app.setValue(builds, forKey: "builds")
    return app
  }

  static func foundBuilds() {
    let builds = [("Notes", "atlas"), ("Atlas", "notes"), ("Mail", "one")].map { name, place in
      let build = SRBuild(atPath: "/\(name).app")
      build.place = place
      return build
    }
    let list = BuildList()
    expect(list.emptyText, "Looking for builds…")
    list.take([])
    expect(list.emptyText?.hasPrefix("No builds yet."), true)
    list.take([app("All", builds)])
    expect(list.selected?.name, "Notes")
    list.move(by: -1)
    expect(list.selected?.name, "Notes")
    list.move(by: 5)
    expect(list.selected?.name, "Mail")
    list.take([app("All", builds.reversed())])
    expect(list.selected?.name, "Mail", "news leave the selection")
    list.take([app("All", builds)])
    list.search = "atlas"
    expect(list.shown.map(\.name), ["Atlas", "Notes"], "names come first")
    expect(list.selected?.name, "Atlas")
    list.search = "nothing"
    list.move(by: 1)
    expect(list.selected == nil, true)
    expect(list.emptyText, "No matching build")
  }
}
