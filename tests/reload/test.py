#!/usr/bin/env python3
"""Checks skyroom reload on two Xcode projects, Solo (one module) and Duo (an app and a Swift package, which it links once
into itself and once as a framework) for iOS and macOS, and on SUI, which swiftc builds.

Usage: tests/reload/test.py [solo] [views] [duo] [cached] [sui] [watch] [mac] [build] [scripts] [trust] [rebuild]     builds them in build/reload, runs them in tools/sandbox, headless
"""
import contextlib
import hashlib
import os
import plistlib
import re
import shlex
import shutil
import signal
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from xml.sax.saxutils import quoteattr

ROOT = Path(__file__).resolve().parents[2]
SKYROOM = "skyroom" if "CHECKS" in os.environ else ROOT / "tools/sandbox"   # tests/check.py has a server of its own
WORK = ROOT / "build/reload" / "-".join([*(sys.argv[1:] or ["all"]), *filter(None, [os.environ.get("RUNTIME_VERSION")])])
RELOADED, FAILED, NEEDS_RELAUNCH = 0, 1, 8
failures = []


def skyroom(*arguments):
    result = subprocess.run([SKYROOM, *arguments], capture_output=True, text=True, timeout=120)
    return result.returncode, result.stdout + result.stderr


def check(what, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + what, flush=True)
    if not ok:
        failures.append(what)
        print("      " + detail.replace("\n", "\n      "), flush=True)


class App:
    command = []

    def __init__(self, name, folder=WORK, settings=(), touched=None, mac=False):
        """Built with xcodebuild, and once more after an edit of `touched` that changes nothing. The build is kept for the next
        run, at the same path, until its sources, its settings or Xcode change."""
        self.name = name
        self.settings = settings
        self.destination = "platform=macOS,arch=arm64" if mac else "generic/platform=iOS Simulator"
        self.project = folder / name
        forget(self.project)
        shutil.rmtree(self.project, ignore_errors=True)
        self.path = self.project / f"dd/Build/Products/{'Debug' if mac else 'Debug-iphonesimulator'}/{name}.app"
        kept = WORK / f"{name}.{self.digest(touched)}.kept"
        if not kept.exists():
            for old in WORK.glob(f"{name}.*.kept"):
                shutil.rmtree(old)
            shutil.copytree(ROOT / "tests/reload" / name, self.project)
            self.build()
            if touched:
                self.edit(touched)
                self.build()
            self.project.rename(kept)
        subprocess.run(["cp", "-Rcp", kept, self.project], check=True)

    def digest(self, touched):
        xcode = Path(subprocess.run(["xcode-select", "-p"], capture_output=True, text=True, check=True).stdout.strip()).parent / "version.plist"
        digest = hashlib.sha256(xcode.read_bytes() + repr((self.arguments(), touched)).encode())
        sources = ROOT / "tests/reload" / self.name
        for file in sorted(file for file in sources.rglob("*") if file.is_file()):
            digest.update(str(file.relative_to(sources)).encode() + b"\0" + hashlib.sha256(file.read_bytes()).digest())
        return digest.hexdigest()[:16]

    def arguments(self):
        return ["build", "-project", self.project / f"{self.name}.xcodeproj", "-scheme", self.name, "-configuration", "Debug",
                "-derivedDataPath", self.project / "dd", "-destination", self.destination, "ARCHS=arm64", *self.settings]

    def build(self):
        name = self.name
        log = WORK / f"{name}.log"
        with open(log, "w") as output:
            status = subprocess.run(["xcodebuild", *self.arguments()], cwd=self.project, stdout=output, stderr=output).returncode
        if status:
            sys.exit(f"{name} doesn't build, see {log}")

    def start(self, *options):
        skyroom("quit", self.name)
        self.process = subprocess.Popen([SKYROOM, "run", "--headless", "--mute", *options, self.path],
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(120):
            if skyroom("eval", self.name, "1")[0] == 0:
                return
            time.sleep(0.25)
        sys.exit(f"{self.name} doesn't start")

    def quit(self):
        skyroom("quit", self.name)
        self.process.wait()

    def tap(self, name, role="button"):
        status, said = skyroom("eval", self.name, f"await app.getByRole('{role}', {{ name: '{name}' }}).tap()")
        if status:
            check(f"tap {name}", False, said)

    def screen(self):
        return skyroom("eval", self.name, "--snapshot", "1")[1]

    def picture(self):
        file = WORK / "screen.png"
        skyroom("screenshot", self.name, "-o", str(file))
        return file.read_bytes()

    def shows(self, what, *wanted, gone=()):
        for _ in range(150):
            screen = self.screen()
            missing = [text for text in wanted if text not in screen] + [f"not {text}" for text in gone if text in screen]
            if not missing:
                break
            time.sleep(0.1)
        check(what, not missing, f"missing: {missing}\n{screen}")

    def write(self, file, text):
        (self.project / file).write_text(text)

    def edit(self, file, *replacements):
        path = self.project / file
        text = path.read_text()
        for old, new in replacements:
            assert old in text, f"{old} isn't in {file}"
            text = text.replace(old, new)
        path.write_text(text)

    def reload(self, what, status=RELOADED, says="", files=()):
        code, said = skyroom("reload", self.name, *self.command, *files)
        check(what, code == status and re.search(says, said) is not None and "could not be replaced" not in said, f"exit {code}, wanted {status} and /{says}/\n{said}")


def solo():
    counter, theme, store, legacy = (f"Sources/{name}.swift" for name in ("CounterView", "Theme", "Store", "Legacy"))
    app = App("Solo", touched=counter)   # leaves CounterView.o, older than the file: it would be the same
    app.start()
    app.tap("Counter")
    app.tap("Tap")
    app.tap("badge 1 own 100")
    kept = ["count is 1", "launches 2", "badge 1 own 101"]
    app.shows("state to keep", *kept)
    app.reload("nothing to do", says="Nothing changed")
    app.write("App.tsx", "export const title = 1;\n")
    app.reload("a file in another language", FAILED, r"^skyroom: App.tsx can't be reloaded, only Swift files can\n$", files=[app.project / "App.tsx"])

    renamed = (app.project / theme).rename(app.project / "Sources/Look.swift")
    app.edit(counter, ("Title one", "Title two"))
    before = app.picture()
    app.reload("text in a body, and a file with another name", says="(?s)Look.swift.*CounterView.body.*only this run has it")
    time.sleep(0.5)
    check("text in a body: drawn before anybody asks for the elements on the screen", app.picture() != before)
    app.shows("text in a body: the screen, with its state", "Title two", *kept)
    app.edit(counter, ('"badge \\(', '"BADGE \\('))
    app.reload("private view", says="Badge.body")
    app.shows("private view: its own state", "BADGE 1 own 101")
    renamed.rename(app.project / theme)
    app.edit(theme, ('"count is', '"total is'), ('"hello"', '"bye"'))
    app.reload("function and constant", says=r"(?s)describe.*initial value: static Theme.greeting")
    app.shows("function and constant: a variable next to them keeps its value", "total is 1", "bye", "launches 2")
    app.edit(store, ("count += 1", "count += 10"))
    app.reload("method of an @Observable class", says=r"Store.increment")
    app.tap("Tap")
    app.shows("method of an @Observable class: called by a button made before", "total is 11")

    app.edit(counter, ('Text("Title two")', 'Text("Title two" + 1)'))
    app.reload("compile error", FAILED, r"CounterView.swift:9:\d+: error: ")
    app.shows("compile error: the app goes on", "Title two", "total is 11")
    app.edit(counter, ('Text("Title two" + 1)', 'Text("Title two").bold().padding()'))
    app.reload("body of another type, not started with --reload", NEEDS_RELAUNCH, "skyroom run --reload")
    app.shows("body of another type, not started with --reload: the app goes on", "Title two", "total is 11")
    app.quit()
    app.start("--sandbox")
    app.reload("an app that can't read its build", FAILED, "run it without --sandbox")
    app.quit()


def views():
    """What only an app started with --reload takes."""
    app = App("Solo")
    counter, theme, store, legacy = (f"Sources/{name}.swift" for name in ("CounterView", "Theme", "Store", "Legacy"))
    app.edit(counter, ('Text("Title one")', 'Text("Title two").bold().padding()'))
    app.start("--reload")
    app.tap("Counter")
    app.tap("Tap")
    app.reload("edits older than the app", says="CounterView.body")
    app.shows("edits older than the app", "Title two")
    app.edit(counter, ("            Badge(taps: taps)", "            HStack {\n                Badge(taps: taps)\n                Fancy()\n            }"))
    app.edit(theme, ("enum Theme {", 'struct Fancy: View {\n    @State private var on = true\n    var body: some View {\n        Toggle("fancy", isOn: $on)\n    }\n}\n\nenum Theme {'))
    app.reload("new view type in another file", says="Fancy.body")
    app.shows("new view type in another file", "fancy", "launches 2")
    app.write("Sources/Fresh.swift", 'import SwiftUI\n\nstruct Fresh: View {\n    var body: some View {\n        Text("fresh")\n    }\n}\n')
    app.edit(theme, ('Toggle("fancy", isOn: $on)', 'VStack {\n            Toggle("fancy", isOn: $on)\n            Fresh()\n        }'))
    app.reload("new file", says="Fresh.swift")
    app.shows("new file", "fancy", "fresh")
    app.edit(theme, ("            Fresh()", "            Fresh().bold()"))
    app.reload("file that uses the new one", says="Reloaded Theme.swift")
    app.edit(theme, ('Toggle("fancy", isOn: $on)', 'Toggle("very fancy", isOn: $on).padding()'))
    app.reload("body of a view that came with a reload", says="Fancy.body")
    app.shows("body of a view that came with a reload", "very fancy")
    app.edit(counter, ("var own = 100", "var own = 100\n    @State private var extra = 7"), ('own \\(own)', 'own \\(own) extra \\(extra)'))
    app.reload("@State added to a view", says="starts over: Solo.Badge")
    app.tap("badge 1 own 100 extra 7")
    app.shows("@State added to a view: the state around it stays", "badge 1 own 101 extra 7", "launches 2")
    app.edit(store, ("    func increment", "    func reset() {\n        count = 0\n    }\n\n    func increment"))
    app.edit(counter, ('Button("Tap") {', 'Button("Reset") { store.reset() }\n            Button("Tap") {'))
    app.reload("method added to a class", says="Store.reset")
    app.tap("Reset")
    app.shows("method added to a class: called", "count is 0", "launches 2")
    app.edit(store, ("        count = 0\n", "        count = 5\n"))
    app.reload("method added to a class: edited", says="Store.reset")
    app.tap("Reset")
    app.shows("method added to a class: the edit is called", "count is 5", "launches 2")
    app.tap("Tap")
    app.edit(counter, ('Button("Reset")', 'Button("Back to 5")'))
    app.reload("method added to a class: a caller edited alone", says="CounterView.body")
    app.tap("Back to 5")
    app.shows("method added to a class: called from a caller edited alone", "count is 5", "launches 3")
    app.edit(store, ("var count = 0", "var count = 0\n    var other = 1"))
    app.reload("stored property added to a class", NEEDS_RELAUNCH, "Store changed.*other")
    app.shows("stored property added to a class: the app goes on", "count is 5", "launches 3")
    app.edit(store, ("\n    var other = 1", ""))

    skyroom("eval", app.name, "await app.getByTestId('BackButton').tap()")   # "Solo" until iOS 27.2, "Back" since 27.3
    app.tap("UIKit")
    app.shows("UIKit screen", "legacy caption", "row 1", "drawer caption, 0 times")
    app.edit(legacy, ('"legacy caption"', '"new caption"'), ('"row \\(', '"ROW \\('), ("        2\n", "        3\n"), ('"drawer caption"', '"opened"'), ('"twin ', '"double '))
    app.reload("view controller and table", says="LegacyController.caption")
    app.shows("view controller and table: drawn again", "new caption", "ROW 2", "opened, 1 times injected", "double 0", "double 1")
    app.edit(legacy, ("    func caption()", '    @objc func added() -> String {\n        "added \\(layouts > 0)"\n    }\n\n    func caption()'), ('"new caption"', "added()"))
    app.reload("method added to a view controller", says="LegacyController.added")
    app.shows("method added to a view controller: called, reads a stored property", "added true")
    app.quit()


def duo(settings=(), everything=True):
    link = WORK / "link"   # a project may be there through a symbolic link, as in /tmp
    link.unlink(missing_ok=True)
    link.symlink_to(WORK)
    app = App("Duo", link, settings)
    books, parts, card, library = "Sources/BooksView.swift", "Sources/Parts.swift", "Kit/Sources/Kit/Card.swift", "Kit/Sources/Kit/Library.swift"
    words = "Kit/Sources/Words/Words.swift"
    app.start("--reload")
    app.tap("Add")
    app.shows("state to keep", "3 books", "card book 2")
    app.edit(words, ("good morning", "good evening"))
    app.reload("package in a framework of its own", says="Reloaded Words.swift")
    app.shows("package in a framework of its own", "good evening", "3 books")
    app.edit(card, ('"card \\(', '"CARD \\('), ("content.padding(4)", "content.padding(4).border(.red)"))
    app.reload("view and modifier of a package", says="Card.body")
    app.shows("view and modifier of a package", "CARD book 2")
    app.edit(parts, ('Text("\\(count) books")', 'Text("\\(count) volumes").bold().padding()'), ("configuration.label", "configuration.label.padding().background(.yellow)"))
    app.reload("function that returns some View, style", says="Reloaded Parts.swift")
    app.shows("function that returns some View: in a file that wasn't edited", "3 volumes")
    if not everything:
        app.quit()
        return
    app.edit(library, ("books.append(title(books.count))", 'await Task.yield()\n        books.append("async " + title(books.count))'))
    app.reload("async method", says="Library.add")
    app.tap("Add")
    app.shows("async method", "CARD async book 3")
    app.edit(parts, ("_ version: Int = 1", '_ version: Int = 2, _ more: String = "x"'), ('"version \\(version)"', '"version \\(version) \\(more)"'))
    app.reload("new default argument: its callers are compiled too", says="DuoApp.swift")
    app.edit(library, ("public func title", 'public func stars(_ count: Int) -> String {\n    String(repeating: "*", count: count)\n}\n\npublic func title'))
    app.edit(books, ("Card(book)", "Card(book + stars(3))"))
    app.reload("new public function of a package", says="stars")
    app.shows("new public function of a package", "CARD Dune***", "4 volumes")
    app.edit(library, ("    public func add()", "    public func empty() {\n        books = [\"none\"]\n    }\n\n    public func add()"))
    app.reload("new public method of a package's class", says="Library.empty")
    app.edit(books, ("Task { await library.add() }", "library.empty()"))
    app.reload("new public method of a package's class: used later", says="Reloaded BooksView.swift")
    app.tap("Add")
    app.shows("new public method of a package's class: called", "CARD none***")
    app.tap("About", role="tab")
    app.shows("another tab", "version 2 x")
    app.quit()


def sui():
    """An app that swiftc built, without Xcode and without -g."""
    source = WORK / "sui" / "SUI.swift"
    source.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy(ROOT / "tests/apps/swiftui/SUI.swift", source)
    app = App.__new__(App)
    app.name, app.project, app.path = "SUI", source.parent, source.parent / "SUI.app"
    shutil.rmtree(app.path, ignore_errors=True)
    shutil.copytree(ROOT / "build/apps/SUI.app", app.path)   # `make test-apps` ran the command below
    command = ["xcrun", "-sdk", "iphonesimulator", "swiftc", "-target", "arm64-apple-ios17.0-simulator", "-parse-as-library", str(source)]
    app.start("--reload")
    app.tap("Row 1")
    app.edit("SUI.swift", ('Text("Detail \\(i)")', 'Text("DETAIL \\(i)").bold()'))
    app.reload("no build to take the command from", FAILED, "--command")
    app.command = ["--command", " ".join(command)]
    app.reload("built by swiftc", says="Reloaded SUI.swift", files=[source])
    app.shows("built by swiftc: the screen it was on", "DETAIL 1")

    many = [source.parent / ("Many" * 20) / f"{'Empty' * 40}{i}.swift" for i in range(2000)]   # more than a command line can hold
    many[0].parent.mkdir(exist_ok=True)
    for file in many:
        file.write_text("")
    (source.parent / "many").write_text("\n".join(map(str, many)))
    command += ["-module-name", "SUI", "-explicit-module-build"]
    subprocess.run([*command, "-typecheck"], check=True)   # makes the modules
    app.command = ["--command", " ".join([*command, f"@{source.parent / 'many'}"])]
    app.edit("SUI.swift", ('Text("DETAIL \\(i)")', 'Text("Detail \\(i) of many")'))
    app.reload("a module with many files", says="Reloaded SUI.swift", files=[source])
    app.shows("a module with many files: the screen it was on", "Detail 1 of many")
    app.quit()


def start_to_watch(name):
    log = WORK / f"{name}-watch.log"
    with open(log, "w") as output:
        watcher = subprocess.Popen([SKYROOM, "reload", name, "--watch"], stdout=output, stderr=output)
    output = open(log)
    wait_for(output, "Watching")
    return watcher, output


def wait_for(output, text):
    said = ""
    for _ in range(600):
        said += output.read()
        if text in said:
            return
        time.sleep(0.1)
    sys.exit(f"--watch didn't say {text!r}:\n{said}")


@contextlib.contextmanager
def dropped_events(watcher, folder):
    """macOS drops events of what changes meanwhile, as of a watcher that is busy with a reload."""
    watcher.send_signal(signal.SIGSTOP)
    folder.mkdir()
    for i in range(20000):
        (folder / f"{i}.txt").touch()
    yield
    time.sleep(1)
    watcher.send_signal(signal.SIGCONT)


def watch():
    app = App("Solo")
    app.start("--reload")
    app.tap("Counter")
    watcher, _ = start_to_watch("Solo")
    with dropped_events(watcher, app.project / "Sources/Many"):
        app.edit("Sources/CounterView.swift", ("Title one", "Title zero"))
    app.shows("--watch: an edit among too many files", "Title zero")
    app.edit("Sources/CounterView.swift", ("Title zero", "Title two"))
    app.shows("--watch: an edit", "Title two")
    app.edit("Sources/CounterView.swift", ('Text("Title two")', "Text(1)"))
    app.edit("Sources/CounterView.swift", ("Text(1)", 'Text("Title three").bold()'))
    app.shows("--watch: after an error", "Title three")
    app.edit("Sources/CounterView.swift", ("Title three", "Title four"))
    time.sleep(0.4)
    app.edit("Sources/CounterView.swift", ("Title four", "Title five"))
    app.shows("--watch: an edit while the one before it compiles", "Title five")
    app.quit()
    try:
        check("--watch: ends with the app", watcher.wait(timeout=10) == FAILED)
    except subprocess.TimeoutExpired:
        watcher.kill()
        check("--watch: ends with the app", False)


def mac():
    app = App("Duo", mac=True)
    books, library, desk, words = "Sources/BooksView.swift", "Kit/Sources/Kit/Library.swift", "Sources/Desk.swift", "Kit/Sources/Words/Words.swift"
    app.start()
    app.tap("Add")
    app.shows("macOS: state to keep", "3 books", "card book 2")
    app.reload("macOS: nothing to do", says="Nothing changed")
    app.edit(books, ("Text(motto())", 'Text("edited")'))
    before = app.picture()
    app.reload("macOS: a view's body", says="BooksView.body")
    time.sleep(0.5)
    check("macOS: a view's body: drawn before anybody asks for the elements on the screen", app.picture() != before)
    app.shows("macOS: a view's body: the screen, with its state", "edited", "3 books", gone=["read more"])
    app.edit(words, ("good morning", "good evening"))
    app.reload("macOS: package in a framework of its own", says="Reloaded Words.swift")
    app.shows("macOS: package in a framework of its own", "good evening", "3 books")
    app.edit(library, ("books.append(title(books.count))", 'books.append("new " + title(books.count))'))
    app.reload("macOS: method of an @Observable class of a package", says="Library.add")
    app.tap("Add")
    app.shows("macOS: method of an @Observable class of a package", "4 books", "card new book 3")
    app.edit(books, ('Text("edited")', 'Text("edited" + 1)'))
    app.reload("macOS: compile error", FAILED, r"(?s)goes on as it was.*BooksView.swift:\d+:\d+: error: ")
    app.edit(books, ('Text("edited" + 1)', 'Text("edited").bold().padding()'))
    app.reload("macOS: body of another type, not started with --reload", NEEDS_RELAUNCH, "skyroom run --reload")
    app.edit(books, ('Text("edited").bold().padding()', 'Text("edited")'))
    app.edit(library, ("    public init() {}", "    public init() {}\n    public var place = 1"))
    app.reload("macOS: stored property added to a class", NEEDS_RELAUNCH, "Library changed.*place")
    app.shows("macOS: stored property added to a class: the app goes on", "edited", "4 books")
    app.quit()

    skyroom_build(app, "macOS: first build", says=FIRST_BUILD, arguments=app.arguments())
    app.start("--reload")
    app.tap("Desk", role="tab")
    app.shows("macOS: AppKit", "desk caption", "row 1", "drawer caption, 0 times")
    app.edit(desk, ('"desk caption"', '"new caption \\(layouts > 0)"'), ('"row \\(', '"ROW \\('), ("        2\n", "        3\n"), ('"drawer caption"', '"opened"'))
    app.reload("macOS: view controller and table", says="DeskController.caption")
    app.shows("macOS: view controller and table: drawn again", "new caption true", "ROW 2", "opened, 1 times injected")
    app.tap("Books", role="tab")
    app.edit(books, ('Text("edited")', 'Text("bold").bold().padding()'))
    app.reload("macOS: body of another type", says="BooksView.body")
    app.shows("macOS: body of another type", "bold")
    app.edit(library, ("public var place = 1", 'public var place = "shelf"'))
    app.reload("macOS: another stored property in a class", says="(?s)Library changed.*Duo runs again")
    app.shows("macOS: another stored property in a class: the build runs", "bold", "2 books")
    app.write(MOTTO, "read less\n")
    app.edit(books, ('Text("bold").bold().padding()', "Text(motto())"))
    app.reload("macOS: resource", says=r"(?s)Motto.txt changed.*Duo runs again")
    app.shows("macOS: resource", "read less")
    app.quit()
    forget(app.project)


def ask_builders(project, wish):
    """Waits for the build services of a project and of those in its folder, which may still plan after a build has ended. Then
    b"q" ends them, and anything else does nothing. Returns what skyroom recorded."""
    recordings = [command.parent for command in Path(tempfile.gettempdir()).glob("skyroom-reload/*/command.plist")
                  if Path(plistlib.loads(command.read_bytes())["directory"]).is_relative_to(project)]
    for recording in recordings:
        with socket.socket(socket.AF_UNIX) as builder:
            if builder.connect_ex(str(recording / "socket")) == 0:
                builder.send(wish)
                builder.recv(1)
    return recordings


def forget(project):
    for recording in ask_builders(project, b"q"):
        shutil.rmtree(recording)


def cached():
    """Duo from Xcode's cache of compilations, which knows the folders of the build by other names and keeps the modules:
    a file of each module."""
    duo([f"{setting}=YES" for setting in ("COMPILATION_CACHE_ENABLE_CACHING", "SWIFT_ENABLE_PREFIX_MAPPING", "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING")], everything=False)


def skyroom_build(app, what, status=RELOADED, says=r"^Built in [\d.]+ s\.$", arguments=(), folder=""):
    result = subprocess.run([SKYROOM, "build", *arguments], cwd=app.project / folder, capture_output=True, text=True, timeout=600)
    said = result.stdout + result.stderr
    check(what, result.returncode == status and re.search(says, said, re.M) is not None, f"exit {result.returncode}, wanted {status} and /{says}/\n{said}")


def templates(name):
    """Those of this SkyRoom: other checks and checkouts run the same app."""
    ps = lambda *options: subprocess.run(["ps", *options], capture_output=True, text=True, errors="replace").stdout.splitlines()
    ours = {line.split()[0] for line in ps("-axEww", "-o", "pid=,command=") if f" SKYROOM_DATA={os.environ.get('SKYROOM_DATA', '')}" in line}
    found = [line.split(None, 2) for line in ps("-axo", "pid=,ppid=,comm=")]
    return {pid for pid, parent, command in found if parent in ours and command == f"skyroom: ready to launch {name}"}


FIRST_BUILD = "with xcodebuild, for it hasn't been built with skyroom yet"
LIBRARY, MOTTO, WORDS = "Kit/Sources/Kit/Library.swift", "Kit/Sources/Kit/Motto.txt", "Kit/Sources/Words/Words.swift"


def aggregate(folder, script="", directory="", settings=""):
    """A project with one target, All, which only runs a script."""
    configuration = {"isa": "XCBuildConfiguration", "name": "Debug", "buildSettings": {}}
    objects = {
        "P": {"isa": "PBXProject", "projectDirPath": directory, "mainGroup": "G", "buildConfigurationList": "L", "targets": ["T"]},
        "G": {"isa": "PBXGroup", "children": ["F"] if settings else [], "sourceTree": "<group>"},
        "F": {"isa": "PBXFileReference", "path": settings, "sourceTree": "<group>", "lastKnownFileType": "text.xcconfig"},
        "L": {"isa": "XCConfigurationList", "buildConfigurations": ["C"]}, "C": configuration | ({"baseConfigurationReference": "F"} if settings else {}),
        "T": {"isa": "PBXAggregateTarget", "name": "All", "buildPhases": ["S"] if script else [], "dependencies": [], "buildConfigurationList": "M"},
        "S": {"isa": "PBXShellScriptBuildPhase", "shellPath": "/bin/sh", "shellScript": script, "files": [], "inputPaths": [], "outputPaths": []},
        "M": {"isa": "XCConfigurationList", "buildConfigurations": ["D"]}, "D": configuration,
    }
    project = folder / f"{folder.name}.xcodeproj"
    project.mkdir(parents=True, exist_ok=True)
    (project / "project.pbxproj").write_bytes(plistlib.dumps({"archiveVersion": "1", "objectVersion": "56", "rootObject": "P", "objects": objects}))


def build():
    """skyroom build, against xcodebuild in the same build folder."""
    app = App("Duo")
    log = WORK / "Duo.log"

    def products():
        return {str(file): hashlib.sha256(file.read_bytes()).hexdigest() for file in app.path.parent.rglob("*") if file.is_file() and not file.is_symlink()}

    def same_as_xcodebuild(what):
        before = products()
        app.build()
        compiled = re.findall(r"^(?:SwiftCompile|SwiftEmitModule|Ld|CpResource) .*", log.read_text(), re.M)
        changed = [file for file, digest in products().items() if before.get(file) != digest]
        check(f"{what}: xcodebuild makes the same", not changed, "\n".join(changed))
        return compiled

    wrong = {"scheme": ["Dou" if argument == "Duo" else argument for argument in app.arguments()],
             "destination": [argument if argument != app.destination else "platform=iOS Simulator,name=None" for argument in app.arguments()],
             "project": ["None.xcodeproj" if str(argument).endswith(".xcodeproj") else argument for argument in app.arguments()]}
    skyroom_build(app, "wrong scheme at first", FAILED, "scheme named", wrong["scheme"])
    skyroom_build(app, "build without a recording", 2, "pass xcodebuild's arguments the first time")
    skyroom_build(app, "first build", says=FIRST_BUILD, arguments=app.arguments())
    app.write("notes.txt", "a file next to the project")
    skyroom_build(app, "without arguments, from the service")
    for what, arguments in wrong.items():
        skyroom_build(app, f"wrong {what}", FAILED, "error: ", arguments)
        skyroom_build(app, f"without arguments after a wrong {what}")
    app.edit(LIBRARY, ("books.count))", "books.count) + 1)"))
    skyroom_build(app, "compile error with other arguments", FAILED, r"Library.swift:\d+:\d+: error: ", [*app.arguments(), f"CONFIGURATION_BUILD_DIR={app.project}/other"])
    app.edit(LIBRARY, ("books.count) + 1)", "books.count))"))
    skyroom_build(app, "compile error with other arguments, corrected")
    check("compile error with other arguments, corrected: they are built again", (app.project / "other/Duo.app/Info.plist").exists())
    skyroom_build(app, "the first arguments again", arguments=app.arguments())
    app.edit(WORDS, ("good morning", "good evening"))
    skyroom_build(app, "an edit")
    compiled = same_as_xcodebuild("an edit")
    check("an edit: xcodebuild has nothing left to do", not compiled, "\n".join(compiled))
    app.edit(WORDS, ("good evening", "good night"))
    app.build()
    before = products()
    skyroom_build(app, "after xcodebuild")
    check("after xcodebuild: nothing is built again", products() == before)

    app.edit(LIBRARY, ("books.count))", "books.count) + 1)"))
    skyroom_build(app, "compile error", FAILED, r"Library.swift:\d+:\d+: error: ")
    app.edit(LIBRARY, ("books.count) + 1)", "books.count))"))
    skyroom_build(app, "compile error, corrected")
    parts = "Sources/Parts.swift"
    before = {file: (app.project / file).read_text() for file in (WORDS, LIBRARY, parts)}
    gone = range(1, 8)
    app.write(WORDS, before[WORDS] + "".join(f'\n@_silgen_name("gone{i}") func gone{i}()' for i in gone)
              + "".join(f"\npublic func uses{i}() {{ {'gone1(); ' if i < 6 else ''}gone{i}() }}" for i in gone))
    undefined = (r"^error: undefined symbol _gone1, referenced from:\n(    Words\.uses\d\(\) -> \(\) in Words\.o\n){3}    and 2 more\n"
                 r"(error: undefined symbol _gone[2-5], referenced from:\n    Words\.uses\d\(\) -> \(\) in Words\.o\n){4}error: 2 more undefined symbol\(s\)\nThe build failed after [\d.]+ s")
    skyroom_build(app, "symbols that aren't there", FAILED, undefined + r"\.$")
    app.write("Sources/Again.swift", "")
    skyroom_build(app, "symbols that aren't there, with xcodebuild", FAILED, undefined + " with xcodebuild")
    app.write(WORDS, before[WORDS])
    for file in LIBRARY, parts:
        app.write(file, before[file] + f'\n@_cdecl("twice") public func in{Path(file).stem}() {{}}\n')
    duplicate = r"(?m)^error: duplicate symbol _twice in:\n(?=.*Parts\.o$|.*\n.*Parts\.o$)(?=.*Kit\.o$|.*\n.*Kit\.o$)    [^/\n]\S+\n    [^/\n]\S+\nThe build failed after [\d.]+ s"
    skyroom_build(app, "a symbol that is there twice", FAILED, duplicate)
    for file, text in before.items():
        app.write(file, text)
    (app.project / "Sources/Again.swift").unlink()
    skyroom_build(app, "symbols corrected", says="with xcodebuild")
    app.edit(LIBRARY, ("public func title", "public func another() {}\n\npublic func title"))
    with contextlib.closing(sqlite3.connect(next((app.project / "dd").rglob("build.db")), isolation_level=None)) as database:
        database.execute("BEGIN EXCLUSIVE")
        skyroom_build(app, "beside another build", FAILED, "(?s)database is locked.*The build failed")
    skyroom_build(app, "after that other build")
    same_as_xcodebuild("after that other build")
    for i, delay in enumerate((0.2, 0.5, 0.8, 1.2, 1.6)):
        app.edit(LIBRARY, ("public func title", f"public func other{i}() {{}}\n\npublic func title"))
        process = subprocess.Popen([SKYROOM, "build"], cwd=app.project, stdout=subprocess.DEVNULL)
        time.sleep(delay)
        process.send_signal(signal.SIGTERM)
        process.wait()
    skyroom_build(app, "after builds that were cancelled")
    same_as_xcodebuild("after builds that were cancelled")
    app.write("Sources/Extra.swift", "let extra = 1\n")
    skyroom_build(app, "new file", says="with xcodebuild, for Extra.swift is new")
    schemes = app.project / "Duo.xcodeproj/xcshareddata/xcschemes"
    schemes.mkdir(parents=True)
    (schemes / "Other.xcscheme").write_text('<Scheme version="1.7"></Scheme>')
    skyroom_build(app, "new scheme", says="with xcodebuild, for xcshareddata is new")
    app.edit("Kit/Package.swift", ("import PackageDescription", "import PackageDescription\n"))
    skyroom_build(app, "package manifest", says="with xcodebuild, for Package.swift changed")
    forget(app.project)

    kit = app.project / "Kit"
    arguments = ["build", "-scheme", "Kit-Package", "-destination", "platform=macOS", "-derivedDataPath", str(app.project / "kit-build"), "CODE_SIGNING_ALLOWED=NO"]
    skyroom_build(app, "package on its own, first build", says=FIRST_BUILD, arguments=arguments, folder="Kit")
    app.edit(WORDS, ("good night", "good day"))
    (kit / ".build").mkdir()
    app.write("Kit/.build/build.db", "of swift build")
    skyroom_build(app, "package on its own, an edit", folder="Kit")
    app.edit(WORDS, ('"good day"', '"good day" + 1'))
    skyroom_build(app, "package on its own, compile error", FAILED, r"Words.swift:\d+:\d+: error: ", folder="Kit")
    app.edit(WORDS, ('"good day" + 1', '"good day"'))
    app.write("Kit/Sources/Words/Extra.swift", "let extra = 1\n")
    skyroom_build(app, "package on its own, new file", says="with xcodebuild, for Extra.swift is new", folder="Kit")
    app.edit("Kit/Package.swift", ("import PackageDescription\n\n", "import PackageDescription\n"))
    skyroom_build(app, "package on its own, manifest", says="with xcodebuild, for Package.swift changed", folder="Kit")
    app.write("Kit/Package@swift-6.0.swift", (kit / "Package.swift").read_text())
    skyroom_build(app, "package on its own, manifest for another version of Swift", says="with xcodebuild, for Kit has other manifests", folder="Kit")
    app.edit("Kit/Package@swift-6.0.swift", ("let package", "let commit = Context.gitInformation?.currentCommit\nlet package"))
    skyroom_build(app, "package on its own, git in the manifest", says="with xcodebuild, for Package@swift-6.0.swift changed", folder="Kit")
    skyroom_build(app, "package on its own, git in the manifest: always", says="with xcodebuild, for Package@swift-6.0.swift asks for the state of git", folder="Kit")

    flat, schemes = app.project / "Flat", app.project / "Flat/.swiftpm/xcode/xcshareddata/xcschemes"
    for folder in flat / "Sub", flat / "Tests", schemes:
        folder.mkdir(parents=True)
    app.write("Flat/Package.swift", """// swift-tools-version: 6.0
import PackageDescription

let package = Package(name: "Flat", platforms: [.macOS(.v15)], targets: [
    .target(name: "Flat", path: ".", exclude: ["Tests", "Flat.xctestplan"]), .testTarget(name: "FlatTests", path: "Tests"),
])
""")
    app.write("Flat/Sub/Flat.swift", "public let flat = 1\n")
    app.write("Flat/Tests/FlatTests.swift", "import Testing\n\n@Test func flat() {}\n")
    target = '{"containerPath": "container:", "identifier": "FlatTests", "name": "FlatTests"}'
    app.write("Flat/Flat.xctestplan", '{"configurations": [{"id": "5E2C9C40-7B0A-4B7E-9B66-0F6B7E3A1D11", "name": "One", "options": {"environmentVariableEntries": [{"key": "FLAVOR", "value": "one"}]}}], '
                                      '"defaultOptions": {}, "testTargets": [{"target": ' + target + '}], "version": 1}')
    (schemes / "Planned.xcscheme").write_text("""<Scheme version="1.7"><BuildAction><BuildActionEntries><BuildActionEntry buildForTesting="YES">
<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="FlatTests" BuildableName="FlatTests" BlueprintName="FlatTests" ReferencedContainer="container:"/>
</BuildActionEntry></BuildActionEntries></BuildAction><TestAction buildConfiguration="Debug"><TestPlans>
<TestPlanReference reference="container:Flat.xctestplan" default="YES"/></TestPlans></TestAction></Scheme>""")
    (schemes / "Other.xcscheme").write_text('<Scheme version="1.7"><TestAction><TestPlans><TestPlanReference reference="container:Gone.xctestplan"/></TestPlans></TestAction></Scheme>')
    skyroom_build(app, "package beside one that was built", 2, "pass xcodebuild's arguments the first time", folder="Flat")
    forget(kit)
    arguments = ["build-for-testing", "-scheme", "Planned", "-destination", "platform=macOS", "-derivedDataPath", str(app.project / "flat-build"), "CODE_SIGNING_ALLOWED=NO"]
    skyroom_build(app, "package with its sources in the root, first build", says=FIRST_BUILD, arguments=arguments, folder="Flat")
    app.edit("Flat/Sub/Flat.swift", ("flat = 1", "flat = 2"))
    skyroom_build(app, "package with its sources in the root, an edit", folder="Flat")
    (flat / "More").mkdir()
    app.write("Flat/More/More.swift", "public let more = 1\n")
    skyroom_build(app, "package with its sources in the root, new folder", says="with xcodebuild, for More is new", folder="Flat")
    app.edit("Flat/Flat.xctestplan", ('"one"', '"two"'))
    skyroom_build(app, "test plan of a package", says="with xcodebuild, for Flat.xctestplan changed", folder="Flat")
    runs = [file.read_text() for file in (app.project / "flat-build/Build/Products").glob("*.xctestrun")]
    check("test plan of a package: what the tests run with", len(runs) == 1 and "<string>two</string>" in runs[0], "\n".join(runs))
    for run in (app.project / "flat-build/Build/Products").glob("*.xctestrun"):
        run.unlink()
    skyroom_build(app, "without its .xctestrun", says=r"with xcodebuild, for \S+\.xctestrun is gone from the build folder", folder="Flat")
    ask_builders(flat, b"?")
    shutil.rmtree(app.project / "flat-build")
    skyroom_build(app, "without its build folder", says="with xcodebuild, for the build folder is new", folder="Flat")
    skyroom_build(app, "another action, with the other arguments of the last build", says=FIRST_BUILD, arguments=["build"], folder="Flat")
    skyroom_build(app, "the action before, with the arguments it had", arguments=["build-for-testing"], folder="Flat")
    skyroom_build(app, "action after an option without a value", says=FIRST_BUILD, arguments=[*arguments[1:], "-quiet", "build-for-testing"], folder="Flat")
    skyroom_build(app, "another action in its place", says=FIRST_BUILD, arguments=["build"], folder="Flat")
    skyroom_build(app, "one action only, which the service knows", folder="Flat")

    empty = app.project / "Empty"
    aggregate(empty, directory="Gone")
    arguments = ["build", "-scheme", "All", "-derivedDataPath", str(app.project / "empty-build")]
    skyroom_build(app, "project whose folder is gone", says=FIRST_BUILD, arguments=arguments, folder="Empty")
    aggregate(empty, 'touch "$PROJECT_FILE_PATH/project.pbxproj"')
    forget(empty)
    skyroom_build(app, "project that its build changes, first build", says=FIRST_BUILD, arguments=arguments, folder="Empty")
    skyroom_build(app, "project that its build changes", says="with xcodebuild, for project.pbxproj changed during the last build", folder="Empty")
    skyroom_build(app, "project that its build writes as it was", folder="Empty")
    aggregate(empty, 'uuidgen > "$PROJECT_FILE_PATH/new"')
    for i in range(3):
        skyroom_build(app, "project that each build changes", says=f"with xcodebuild, for {['project.pbxproj changed', 'new changed during the last build'][i > 0]}", folder="Empty")
    aggregate(empty)
    skyroom_build(app, "build folder of its own", says=FIRST_BUILD, arguments=[*arguments[:-1], str(app.project / "other-build"), f"SYMROOT={app.project}/products"], folder="Empty")
    forget(app.project)


def trust():
    """A plugin and a macro of a package that Xcode doesn't trust, and what is said of a build that failed."""
    app, package = WORK / "Trust", WORK / "Extra.git"
    forget(app)
    for folder in (app, package, WORK / "trust-build"):
        shutil.rmtree(folder, ignore_errors=True)
    files = {
        "Package.swift": """// swift-tools-version: 6.0
import CompilerPluginSupport
import PackageDescription
let package = Package(name: "Extra", platforms: [.macOS(.v14)], products: [.library(name: "Extra", targets: ["Extra"])],
                      targets: [.target(name: "Extra", dependencies: ["Words"], plugins: ["Maker"]), .macro(name: "Words"), .plugin(name: "Maker", capability: .buildTool())])
""",
        "Sources/Extra/Extra.swift": "public let extra = 1\n",
        "Sources/Words/main.swift": "print()\n",
        "Plugins/Maker/Maker.swift": """import PackagePlugin
@main struct Maker: BuildToolPlugin {
  func createBuildCommands(context: PluginContext, target: Target) -> [Command] { [] }
}
""",
    }
    commit = "commit refs/heads/main\ncommitter test <> 0 +0000\ndata 0\n"
    commit += "".join(f"M 100644 inline {name}\ndata {len(text)}\n{text}\n" for name, text in files.items())
    subprocess.run(["git", "init", "-q", "--bare", package], check=True)
    subprocess.run(["git", "-C", package, "fast-import", "--quiet"], input=commit, text=True, check=True)
    (app / "Sources/Trust").mkdir(parents=True)
    (app / "Sources/Trust/Trust.swift").write_text("import Extra\n")
    (app / "Package.swift").write_text(f"""// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Trust", platforms: [.macOS(.v14)], products: [.library(name: "Trust", targets: ["Trust"])], dependencies: [.package(url: "{package.as_uri()}", branch: "main")],
                      targets: [.target(name: "Trust", dependencies: [.product(name: "Extra", package: "Extra")])])
""")

    def builds(what, status, says, *options):
        command = [SKYROOM, "build", "-scheme", "Trust", "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", WORK / "trust-build", "-packageCachePath", WORK / "trust-build/cache", *options]
        result = subprocess.run(command, cwd=app, capture_output=True, text=True, timeout=300)
        said = result.stdout + result.stderr
        check(what, result.returncode == status and re.search(says, said, re.M | re.S) is not None, f"exit {result.returncode}, wanted {status} and /{says}/\n{said}")

    skips = ["-skipPackagePluginValidation", "-skipMacroValidation"]
    plugin = r"^error: Plugin “Maker” from package “extra” must be enabled before it can be used\. If you trust it, pass -skipPackagePluginValidation\nThe build failed "
    builds("plugin that isn't trusted", FAILED, plugin + "after .*" + FIRST_BUILD)
    builds("plugin that isn't trusted, again", FAILED, plugin + "after .*with xcodebuild, for the last build failed")
    builds("macro that isn't trusted", FAILED, r"error: Macro “Words” from package “Extra” must be enabled before it can be used\. If you trust it, pass -skipMacroValidation\n", skips[0])
    builds("plugin and macro that are trusted", RELOADED, "^Built in ", *skips)
    forget(app)


def scripts():
    """The scripts that a scheme runs before and after a build: which, in what order, with what environment and with what effect when one
    fails, each time as xcodebuild does with the same project."""
    project, out = WORK / "Scripts", WORK / "ran"
    forget(project)
    shutil.rmtree(project, ignore_errors=True)
    aggregate(project, 'test ! -e "$SRCROOT/broken"', settings=".Base.xcconfig")
    (project / ".Base.xcconfig").write_text('#include? "Flavor.xcconfig"\nGREETING = Hello, Zoë $(MORE:default=you)\n')
    (project / "Flavor.xcconfig").write_text("FLAVOR = one\n")
    schemes = project / "Scripts.xcodeproj/xcshareddata/xcschemes"
    schemes.mkdir(parents=True)
    reference = '<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="T" BuildableName="All" BlueprintName="All" ReferencedContainer="container:Scripts.xcodeproj"/>'
    nested = f"xcodebuild -project '{project}/Scripts.xcodeproj' -target All SYMROOT='{WORK}/nested' OBJROOT='{WORK}/nested'"
    controls = WORK / "controls"
    script = f""". '{controls}'
echo "$SCHEME_ACTION_NAME ${{ZSH_VERSION:+zsh }}$FLAVOR" >> '{out}/order'
env -0 > "{out}/$SCHEME_ACTION_NAME"
echo "said by $SCHEME_ACTION_NAME"
[ "$fail" != "$SCHEME_ACTION_NAME" ] || exit 1
eval "$do"
"""

    def action(title, shell="/bin/sh", settings=True):
        return ('<ExecutionAction ActionType="Xcode.IDEStandardExecutionActionsCore.ExecutionActionType.ShellScriptAction">'
                f"<ActionContent title={quoteattr(title)} shellToInvoke={quoteattr(shell)} scriptText={quoteattr(script)}>"
                f"{f'<EnvironmentBuildable>{reference}</EnvironmentBuildable>' if settings else ''}</ActionContent></ExecutionAction>")

    def write_scheme(name, *attributes):
        (schemes / f"{name}.xcscheme").write_text(f"""<Scheme version="1.7"><BuildAction {' '.join(attributes)}>
<PreActions>{action('First "one" & \\ two')}{action("Second", "/bin/zsh", settings=False)}</PreActions><PostActions>{action("Third")}{action("Fourth")}</PostActions>
<BuildActionEntries><BuildActionEntry buildForRunning="YES">{reference}</BuildActionEntry></BuildActionEntries></BuildAction></Scheme>""")

    def ran(command, variables={}, fail="", do=""):
        """The exit status, the order, and the environment of each script. They run `do`, and `fail` fails."""
        controls.write_text(f"fail={shlex.quote(fail)}\ndo={shlex.quote(do)}\n")
        shutil.rmtree(out, ignore_errors=True)
        out.mkdir()
        result = subprocess.run(command, cwd=project, capture_output=True, text=True, timeout=120, env=os.environ | {"ODD": 'a "b" \\\\ \'c\nd$e\\', "CONTROL": "".join(map(chr, range(1, 32))) + "\x7fé\\a"} | variables)
        order = (out / "order").read_text().splitlines() if (out / "order").exists() else []
        environments = {}
        for file in out.iterdir():
            entries = (entry.partition("=") for entry in file.read_text().split("\0") if file.name != "order")
            environments[file.name] = {name: list(dict.fromkeys(value.split(":"))) if name == "PATH" else value   # tools/sandbox adds folders again
                                       for name, _, value in entries if not re.match(r"SKYROOM|LLVM_PROFILE_FILE|_$", name)}
        return result.returncode != 0, order, environments, result.stdout + result.stderr

    def same(what, scheme="Scripts", says=r"^Built in [\d.]+ s\.$", fail="", do="", **variables):
        arguments = ["build", "-scheme", scheme, "-derivedDataPath", str(WORK / "scripts-build")]
        failed, order, environments, said = ran([SKYROOM, "build", *arguments], variables, fail, do)
        check(f"{what}: says", re.search(says, said, re.M) is not None, f"wanted /{says}/\n{said}")
        expected = ran(["xcodebuild", *arguments], variables, fail, do)
        check(f"{what}: as xcodebuild", (failed, order) == expected[:2], f"failed: {failed}, ran: {order}\nxcodebuild: {expected[:2]}\n{said}")
        recorder = {"SWBBUILDSERVICE_PATH", "SWIFT_DETERMINISTIC_HASHING"} if "with xcodebuild" in said else set()
        different = [f"{title}: {name} is {mine.get(name)!r}, with xcodebuild {theirs.get(name)!r}" for title, theirs in expected[2].items()
                     for mine in [environments.get(title, {})] for name in sorted({*mine, *theirs} - recorder) if mine.get(name) != theirs.get(name)]
        check(f"{what}: the same environment", not different, "\n".join(different))

    write_scheme("Scripts")
    write_scheme("Always", 'runPostActionsOnFailure="YES"')
    variable = "with xcodebuild, for the variable {} has another value".format
    first = 'First "one" & \\ two'
    same("first build, a script fails", says=r"(?s)^said by First(?!.*^    export ).*Run custom shell script 'First.*" + FIRST_BUILD, fail=first)
    same("first build that gets to Xcode's build service", says="with xcodebuild, for the last build failed", CONFIGURATION="Debug", SCHEME_NAME="Scripts", LABEL="a", do=nested)
    same("without variables that are settings too", says=variable("(CONFIGURATION|SCHEME_NAME|LABEL)"), LABEL="b")
    same("without a variable that isn't a setting", says=variable("LABEL"))
    same("another terminal", TERM_SESSION_ID="2")
    same("another command of an agent", CODEX_TOOL_CALL_ID="2", ANTIGRAVITY_SOURCE_METADATA="2", OPENCODE_SESSION_ID="2")
    same("a variable that a setting refers to", says=variable("MORE"), MORE="all")
    same("an empty variable", says=variable("(MORE|PRODUCT_NAME)"), PRODUCT_NAME="")
    same("without an empty variable", says=variable("PRODUCT_NAME"))
    said = ran([SKYROOM, "build"], do=f"for i in $(seq 1000) 1; do echo {'/folder' * 9}/$i{'/folder' * 9}/file.c:1:2: warning: {'unused ' * 9}; done")[3]
    places = re.findall(r"/(\d+)/\S+: warning: ", said)
    check("warnings that differ only in the middle, each once", places == [str(i) for i in range(1, 1001)], said[:2000])
    same("a script before the build fails", says=r"(?s)error: the scheme's script 'First \"one\" & . two' failed\nsaid by First.*^The build failed after [\d.]+ s\.$", fail=first)
    same("a script after the build fails", says=r"(?s)error: the scheme's script 'Third' failed\nsaid by Third.*^The build failed after [\d.]+ s\.$", fail="Third")
    same("first build, scripts after one that failed", "Always", says=FIRST_BUILD)
    (project / "broken").touch()
    same("the build fails", says=r"^The build failed after [\d.]+ s\.$")
    same("the build fails, scripts after it all the same", "Always", says=r"^The build failed after [\d.]+ s\.$")
    (project / "broken").unlink()
    (project / "Flavor.xcconfig").write_text("FLAVOR = two\nLABEL = c\n")
    same("another setting", says="with xcodebuild, for (Flavor.xcconfig changed|the variable LABEL has)", LABEL="c")
    with (project / ".Base.xcconfig").open("a") as base:
        base.write("SHAPE = round\n")
    same("another setting in a hidden file", says="with xcodebuild, for .Base.xcconfig changed", LABEL="c")
    same("a variable that is a setting now", says=variable("LABEL"), LABEL="d")
    same("without a variable that is a setting now", says=variable("LABEL"))
    (project / "Flavor.xcconfig").write_text("FLAVOR = three\n")
    write = f"cp '{project}/Flavor.xcconfig' '{project}/new'; mv '{project}/new' '{project}/Flavor.xcconfig'"
    same("a script that writes a setting as it was, which changed before", says="with xcodebuild, for Flavor.xcconfig changed", do=write)
    same("a script that writes a setting as it was", do=write)
    once, each = f"[ -e '{schemes}/Extra.xcscheme' ] || touch '{schemes}/Extra.xcscheme'", f"uuidgen > '{schemes}/Extra.xcscheme'"
    said = ran([SKYROOM, "build"], do=once)[3]
    check("a script changes the project: says", "with xcodebuild, for Extra.xcscheme is new" in said, said)
    same("a script that changed the project")
    said = ran([SKYROOM, "build"], do=each)[3]
    check("a script changes the project each time: says", "with xcodebuild, for Extra.xcscheme changed" in said, said)
    same("a script that changes the project each time", says="with xcodebuild, for Extra.xcscheme changed during the last build", do=each)
    (project / "broken").touch()
    same("a script that changed the project, and a build that fails", says="with xcodebuild, for Extra.xcscheme changed during the last build")
    (project / "broken").unlink()
    same("a script that hasn't run", says="with xcodebuild, for a script of the scheme hasn't run yet")
    same("all scripts again")
    scheme = schemes / "Scripts.xcscheme"
    scheme.write_text(scheme.read_text().replace("</PreActions>", '<ExecutionAction ActionType="Mail"><ActionContent title="Mail"/></ExecutionAction></PreActions>'))
    said = [ran([SKYROOM, "build"])[3] for _ in range(2)][1]
    check("an action that isn't a script: says", "with xcodebuild, for the scheme does more than run scripts before or after a build" in said, said)
    forget(project)


def rebuild():
    """skyroom reload when it can't do without a build, and builds for testing."""
    app = App("Duo")
    app.write("Duo.xcconfig", "")   # its folder, which the build folder is in, is watched
    app.settings = [*app.settings, "-xcconfig", app.project / "Duo.xcconfig"]
    books, model = "Sources/BooksView.swift", "Sources/Model.xcdatamodeld/Model.xcdatamodel"
    (app.project / model).mkdir(parents=True)
    app.write(f"{model}/contents", """<model type="com.apple.IDECoreDataTools.DataModel" documentVersion="1.0" sourceLanguage="Swift">
<entity name="Item" representedClassName="Item" codeGenerationType="class"><attribute name="stamp" optional="YES" attributeType="Date"/></entity></model>""")
    skyroom_build(app, "first build", says=FIRST_BUILD, arguments=app.arguments())
    app.start()
    app.reload("nothing to do after the first build, which generated Swift files", says="Nothing changed")
    app.quit()
    old = templates("Duo")
    app.edit(WORDS, ("good morning", "good night"))
    skyroom_build(app, "an edit")
    for _ in range(100):
        if templates("Duo") - old:
            break
        time.sleep(0.1)
    check("the build has its template before it is run", len(old) == 1 and len(templates("Duo") - old) == 1)

    app.start()
    app.tap("Add")
    app.shows("the app that was built", "good night", "read more", "3 books")
    app.reload("nothing to do", says="Nothing changed")
    app.edit(WORDS, ("good night", "good evening"))
    skyroom_build(app, "an edit while the app runs")
    app.reload("what a build made", says=r"Reloaded .* s\)\s*\Z")
    app.shows("what a build made", "good evening")
    app.write(MOTTO, "read less\n")
    app.reload("resource", says=r"(?s)Motto.txt changed.*Built in [\d.]+ s\. Duo runs again")
    app.shows("resource", "read less", "2 books")
    app.reload("resource: once", says="Nothing changed")
    app.edit(LIBRARY, ('["Dune", "Emma"]', '["Dune", "Emma"]\n    public var place = "shelf"'), ('"book \\(number)"', '"volume \\(number)"'))
    app.reload("stored property added to a class", says="(?s)Library changed.*Duo runs again")
    app.tap("Add")
    app.shows("stored property added to a class", "card volume 2")
    app.write(MOTTO, "read on\n")
    app.edit(books, ("Text(motto())", "Text(motto() + 1)"))
    app.reload("resource and a compile error", FAILED, r"(?s)BooksView.swift:\d+:\d+: error: .*goes on as it was")
    app.shows("resource and a compile error: the app goes on", "card volume 2")
    app.edit(books, ("Text(motto() + 1)", "Text(motto())"))
    app.reload("resource and a compile error, corrected", says="Duo runs again")
    app.shows("resource and a compile error, corrected", "read on")
    watcher, output = start_to_watch("Duo")
    app.write(MOTTO, "read again\n")
    wait_for(output, "runs again")
    app.shows("--watch: resource", "read again")
    app.edit("Kit/Package.swift", ("import PackageDescription", "import PackageDescription\n"))
    wait_for(output, "runs again")
    app.edit(WORDS, ("good evening", "good day"))
    app.shows("--watch: goes on with the new process", "good day")
    app.edit(books, ("Text(motto())", "Text(motto() + 1)"))
    wait_for(output, "goes on as it was")
    app.write("Duo.xcconfig", "// built by xcodebuild\n")
    app.write(MOTTO, "read a lot\n")
    wait_for(output, "the build failed")
    time.sleep(5)   # there can be several events for one edit
    output.read()
    with dropped_events(watcher, app.project / "dd/Many"):
        pass
    time.sleep(3)
    said = output.read()
    check("--watch: a build that failed isn't repeated without an edit", "starting the app again" not in said, said)
    app.edit(books, ("Text(motto() + 1)", "Text(motto())"))
    wait_for(output, "runs again")
    app.shows("--watch: an edit after a build that failed", "read a lot")
    app.quit()
    check("--watch: ends with the app", watcher.wait(timeout=10) == FAILED)

    for_testing = ["build-for-testing", *app.arguments()[1:]]
    app.edit(WORDS, ('"good day"', '"good day" + 1'))
    skyroom_build(app, "compile error in the first build for testing", FAILED, r"Words.swift:\d+:\d+: error: ", for_testing)
    app.edit(WORDS, ('"good day" + 1', '"good day"'))
    skyroom_build(app, "compile error in the first build for testing, corrected", says="^Built in", arguments=for_testing)
    check("compile error in the first build for testing, corrected: there is a test run", list(app.path.parent.parent.glob("*.xctestrun")) != [])
    skyroom_build(app, "the next build for testing", arguments=for_testing)

    phase = f'{{isa = PBXShellScriptBuildPhase; alwaysOutOfDate = 1; shellPath = /bin/sh; shellScript = "[ -e leave ] || {{ cp {MOTTO} {MOTTO}.new; mv {MOTTO}.new {MOTTO}; }}; [ ! -e during.sh ] || sh during.sh"; files = (); }}'
    last = '{isa = PBXShellScriptBuildPhase; alwaysOutOfDate = 1; shellPath = /bin/sh; shellScript = "[ ! -e last.sh ] || sh last.sh"; files = (); }'
    app.edit("Duo.xcodeproj/project.pbxproj", ("buildPhases = (", "buildPhases = (B1, "), ("); buildRules", ", B2); buildRules"), ("objects = {\n", f"objects = {{\nB1 = {phase};\nB2 = {last};\n"),
             ("PRODUCT_BUNDLE_IDENTIFIER", "EXCLUDED_SOURCE_FILE_NAMES = Excluded.swift; PRODUCT_BUNDLE_IDENTIFIER"))
    app.write("Sources/Excluded.swift", "struct BooksView {}\n")
    for _ in range(2):
        skyroom_build(app, "a build that writes a resource as it was", says="^Built in", arguments=app.arguments())
    app.start()
    app.reload("a resource that the build writes as it was", says="Nothing changed")
    app.edit(WORDS, ("good day", "good evening"))
    skyroom_build(app, "the next build that writes it")
    app.reload("an edit beside it", says="^Reloaded Words.swift")
    app.write(MOTTO, "read the end\n")
    app.reload("an edit of that resource", says="(?s)Motto.txt changed.*Duo runs again")
    app.shows("an edit of that resource", "read the end")
    app.write(MOTTO, "read again\n")
    app.reload("as it was before the edit", says="(?s)Motto.txt changed.*Duo runs again")
    app.reload("as it was before the edit: once", says="Nothing changed")
    app.write("during.sh", f"rm during.sh; echo read during the build > {MOTTO}")
    skyroom_build(app, "a build during which the resource is edited")
    app.reload("a resource that was edited during a build", says="(?s)Motto.txt changed.*Duo runs again")
    app.reload("a resource that was edited during a build: once", says="Nothing changed")
    app.write("leave", "")
    slow = "".join(f'func slow{i}(_ a: [Int]) -> [String] {{ a.map {{ $0 * {i} }}.filter {{ $0 > 2 }}.map {{ "\\($0)" }} }}\n' for i in range(500))
    app.edit(books, ("Text(motto())", 'Text(motto())\n            Text("edit 0")'), ("struct BooksView", f"{slow}\nstruct BooksView"))
    text = (app.project / books).read_text()
    later = lambda command: app.write("during.sh", f"rm during.sh; (sleep 1; {command}) > /dev/null 2>&1 &")
    app.edit(WORDS, ('"good evening"', '"good evening" + 1'))
    app.edit("Kit/Package.swift", ("import PackageDescription", "import PackageDescription\n"))
    skyroom_build(app, "compile error in a later build for testing", FAILED, r"Words.swift:\d+:\d+: error: ", for_testing)
    app.edit(WORDS, ('"good evening" + 1', '"good evening"'))
    app.edit("Kit/Package.swift", ("import PackageDescription\n", "import PackageDescription"))
    app.write(MOTTO, "read after the error\n")
    app.reload("a resource after a build for testing that failed", says="(?s)Motto.txt changed.*Duo runs again")
    for_mac = [argument if argument != app.destination else "platform=macOS,arch=arm64" for argument in app.arguments()]
    skyroom_build(app, "the first build for the Mac", says=FIRST_BUILD, arguments=for_mac)
    app.write(MOTTO, "read beside the Mac\n")
    app.reload("a resource after a build for the Mac", says="(?s)Motto.txt changed.*Duo runs again")
    app.shows("a resource after a build for the Mac", "read beside the Mac")
    cases = [(when, how) for when in ("reload after the build", "reload during the build", "the app starts after the build") for how in ("the service", "xcodebuild")]
    cases += [("reload after another build, for the Mac", "the service"), ("reload after the build was cancelled", "the service"),
              ("reload during the build", "a first one with other arguments"), ("reload after the build was cancelled", "a first one with other arguments")]
    for i, (when, how) in enumerate(cases, 1):
        what = f"a file that was edited while {how} compiled it, {when}"
        app.write(books, text.replace("edit 0", f"edit {i}0"))
        app.write("edited.swift", text.replace("edit 0", f"edit {i}1"))
        later(f"cp edited.swift {books}")
        app.write("last.sh", "rm last.sh; touch compiled; for i in $(seq 600); do [ -e compiled ] || break; sleep 0.1; done")
        if how == "xcodebuild":
            app.edit("Kit/Package.swift", ("import PackageDescription", "import PackageDescription\n"))
        if when.startswith("the app"):
            app.quit()
        build = subprocess.Popen([SKYROOM, "build", *app.arguments(), *([f"CASE={i}"] if how.startswith("a first") else [])], cwd=app.project, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        while not (app.project / "compiled").exists() and build.poll() is None:
            time.sleep(0.1)
        if when == "reload during the build":
            app.reload(what, says="^Reloaded BooksView.swift")
            app.shows(f"{what}: then", f"edit {i}1")
        cancelled = when.endswith("cancelled")
        if cancelled:
            build.terminate()
            build.wait()
        (app.project / "compiled").unlink(missing_ok=True)
        said = build.communicate()[0]
        check(f"{what}: the build", build.returncode != 0 if cancelled else build.returncode == 0 and ("with xcodebuild" in said) == (how != "the service"), said)
        if when.startswith("the app"):
            app.start()
        if when.endswith("the Mac"):
            skyroom_build(app, f"{what}: the other build", says="^Built in", arguments=for_mac)
        if when != "reload during the build":
            app.reload(what, says="^Reloaded BooksView.swift")
        app.shows(what, f"edit {i}1")
        app.reload(f"{what}: once", says="Nothing changed")
        app.shows(f"{what}: still", f"edit {i}1")
    app.quit()
    app.write(books, text)
    later("echo 'let added = 1' > Sources/Added.swift")
    skyroom_build(app, "a build during which a file is added", arguments=app.arguments())
    (app.project / "Sources/Excluded.swift").touch()
    (app.project / "Sources/.#Hidden.swift").symlink_to("nowhere")
    app.start()
    app.reload("a file that was added during a build", says="^Reloaded .*Added.swift")
    app.reload("a file that was added during a build: once", says="Nothing changed")
    package, project = ("import PackageDescription", "import PackageDescription\n"), "echo >> Duo.xcodeproj/project.pbxproj"
    app.write("during.sh", f"rm during.sh; {project}")
    app.edit("Kit/Package.swift", package)
    skyroom_build(app, "a build with xcodebuild during which the project is edited", says="with xcodebuild, for Package.swift changed")
    app.reload("a project that was edited during a build", says="(?s)project.pbxproj changed during the last build.*Duo runs again")
    app.reload("a project that was edited during a build: once", says=r"^Nothing changed since the last build or reload\.\n$")
    app.write("during.sh", project)
    app.edit("Kit/Package.swift", package)
    app.reload("a project that each build changes", says="(?s)Package.swift changed.*Duo runs again")
    app.reload("a project that each build changes, again", says="(?s)project.pbxproj changed during the last build.*Duo runs again")
    app.reload("a project that each build changes: no more", says=r"^Nothing changed since .*\nproject.pbxproj changed during each of the last two builds: if you edited it")
    app.quit()
    forget(app.project)

    app = App("Solo")
    products = app.project / "dd/Build/Products/Out"
    app.path = products / "Solo.app"
    skyroom_build(app, "build folder with a name of its own", says=FIRST_BUILD, arguments=[*app.arguments(), f"CONFIGURATION_BUILD_DIR={products}"])
    app.start()
    app.edit("Solo.xcodeproj/project.pbxproj", ("objects = {\n", "objects = {\n\n"))
    app.reload("build folder with a name of its own: the project", says="(?s)project.pbxproj changed.*Solo runs again")

    app.quit()
    app.write("Sources/Extra.swift", 'func extra() -> String { "Title two" }\n')
    app.start()
    app.tap("Counter")
    app.edit("Sources/CounterView.swift", ('"Title one"', "extra()"))
    skyroom_build(app, "a file that the app is older than", says="^Built in")
    app.reload("code from a file that the app is older than", says="^Reloaded CounterView.swift")
    app.shows("code from a file that the app is older than", "Title two")
    app.quit()
    forget(app.project)

    app = App("Solo")
    made = "Sources/Made.txt"
    outputs = ", ".join(f'"$(SRCROOT)/Sources/Made.{kind}"' for kind in ("txt", "h", "bundle"))
    phase = f'{{isa = PBXShellScriptBuildPhase; alwaysOutOfDate = 1; outputPaths = ({outputs}); shellPath = /bin/sh; shellScript = "sh make.sh"; files = (); }}'
    app.edit("Solo.xcodeproj/project.pbxproj", ("buildPhases = (", "buildPhases = (B1, B2, "), ("objects = {\n", f"objects = {{\nB1 = {phase};\nB2 = {{isa = PBXResourcesBuildPhase; files = (); }};\n"))
    app.write("make.sh", "while [ -e wait ]; do touch waiting; sleep 0.1; done\ncp words.txt Sources/Made.txt\ntouch Sources/Made.h Sources/Made.bundle/Made.txt\n")
    (app.project / "Sources/Made.bundle").mkdir()
    for file, text in {"words.txt": "one\n", made: "one\n", "Sources/Made.h": "", "Sources/Made.bundle/Made.txt": ""}.items():
        app.write(file, text)
    skyroom_build(app, "the first build of an app with a resource that it makes", says=FIRST_BUILD, arguments=app.arguments())
    app.start()
    app.reload("a resource that the first build made", says="Nothing changed")
    app.edit("Sources/CounterView.swift", ("Title one", "Title two"))
    app.reload("an edit after the first build", says="^Reloaded CounterView.swift")
    app.write("words.txt", "two\n")
    skyroom_build(app, "a build that makes another resource")
    app.reload("a resource that a build made while the app ran", says="(?s)Made.txt changed.*Solo runs again")
    check("a resource that a build made while the app ran: it is in the app", (app.path / "Made.txt").read_text() == "two\n")
    app.reload("a resource that a build made while the app ran: once", says="Nothing changed")
    app.write(made, "three\n")
    app.reload("an edit of a resource that the build makes", says="(?s)Made.txt changed.*Solo runs again")
    app.quit()
    app.write("words.txt", "four\n")
    app.write("wait", "")
    build = subprocess.Popen([SKYROOM, "build", *app.arguments()], cwd=app.project, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    while not (app.project / "waiting").exists() and build.poll() is None:
        time.sleep(0.1)
    app.start()
    (app.project / "wait").unlink()
    check("a build that makes a resource after the app started", build.wait() == 0)
    app.reload("a resource that a build made after the app started", says="(?s)Made.txt changed.*Solo runs again")
    app.quit()
    forget(app.project)


def main():
    tests = {"solo": solo, "views": views, "duo": duo, "cached": cached, "sui": sui, "watch": watch, "mac": mac, "build": build, "scripts": scripts, "trust": trust, "rebuild": rebuild}
    WORK.mkdir(parents=True, exist_ok=True)
    try:
        for name in sys.argv[1:] or tests:
            print(f"-- {name}")
            tests[name]()
    finally:
        skyroom("stop")
    print(f"{len(failures)} failed" if failures else "all passed")
    return bool(failures)


if __name__ == "__main__":
    sys.exit(main())
