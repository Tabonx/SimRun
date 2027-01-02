"""The exit statuses of the commands (docs/reference.md), and what they say of an app that has ended."""
import os
import re
import signal
import socket
import subprocess
import time
import unittest

from skyroom import FAIL_TEST, OVERLAYS, SANDBOX, SUI, block, launch, skyroom, skyroom_json


class Exits(unittest.TestCase):
    def test_crash_in_a_script(self):
        launch(FAIL_TEST)
        crash = "objc.send('FailTest', 'abort')"
        status, reply = skyroom_json("eval", "FailTest", "await app.tap(1, 2); " + crash)
        self.assertEqual((status, reply["error"]["code"]), (6, "app_exited"), reply)
        self.assertEqual(reply["sent"], {"count": 1, "last": ["app.tap(1, 2)"]})
        self.assertIn("SRSend", "\n".join(reply["error"]["exit"]["backtrace"]))
        for command in ("eval", "screenshot"):   # says why it is no longer there
            args = [command, "FailTest"] + (["1"] if command == "eval" else [])
            self.assertEqual(skyroom_json(*args)[0], 6)
        status, reply = skyroom_json("logs", "FailTest", "-n", "5")
        self.assertEqual((status, len(reply["lines"]), reply["exit"]["signal"]), (0, 5, "SIGABRT"))

    def test_crash_in_what_takes_the_text(self):
        for action in ("fill", "type"):
            with self.subTest(action):
                launch(FAIL_TEST)
                field = ("const f = objc.send(objc.send('UITextField', 'alloc'), 'init'); objc.send(f, 'setFrame:', { x: 20, y: 300, width: 200, height: 40 });"
                         "objc.send(f, 'setAccessibilityIdentifier:', 'field'); objc.send(f, 'addTarget:action:forControlEvents:', objc.class('FailTest'), 'abort', 1 << 17);"
                         "objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'addSubview:', f);")
                status, reply = skyroom_json("eval", "FailTest", f"{field} await app.getByTestId('field').{action}('abc')")
                self.assertEqual((status, reply["sent"]["last"]), (6, [f"getByTestId('field').{action}(…)"]), reply)

    def test_says_that_an_app_killed_just_before_has_gone(self):
        for _ in range(3):
            pid = launch(FAIL_TEST)[1]["pid"]
            much = "globalThis.much = []; for (let i = 1; i < 7; i++) { much.push(new Uint8Array(25e7).fill(i)); await sleep(1); }"
            self.assertEqual(skyroom("eval", str(pid), much).returncode, 0)   # it takes a while to go
            os.kill(pid, signal.SIGKILL)
            scripts = []
            for _ in range(6):
                scripts.append(subprocess.Popen([SANDBOX, "eval", str(pid), "1"], stderr=subprocess.PIPE, text=True))
                time.sleep(0.004)
            for script in scripts:
                said = script.communicate(timeout=30)[1]
                self.assertEqual(script.returncode, 6, said)

    def test_says_how_to_start_an_app_again_that_has_quit(self):
        pid = launch(FAIL_TEST)[1]["pid"]
        skyroom("quit", "FailTest")
        self.assertIn(f"`skyroom relaunch {pid}` starts it again", skyroom("eval", str(pid), "1").stderr)

    def test_says_that_an_app_has_gone_that_a_command_waits_for(self):
        picture = os.path.join(os.path.dirname(FAIL_TEST), "screen.png")
        for command in ["screenshot", "FailTest", "-o", picture], ["pick", "FailTest", FAIL_TEST]:
            with self.subTest(command[0]):
                pid = launch(FAIL_TEST)[1]["pid"]
                self.addCleanup(block("FailTest", 20).wait)
                waiting = subprocess.Popen([SANDBOX, *command], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                time.sleep(0.5)
                os.kill(pid, signal.SIGKILL)
                said = waiting.communicate(timeout=6)[1]
                self.assertEqual(waiting.returncode, 6, said)

    def test_mini_draws_more_than_its_display_has(self):
        launch("-d", "iPhone 13 mini", SUI)
        screen = skyroom("eval", "SUI", "const s = app.screen(); await app.getByRole('button', { name: 'Increment' }).tap(); "
                                       "return [s.width, s.height, await app.getByText('Count: 1').first().isVisible()].join()")
        self.assertEqual(screen.stdout.strip(), "375,812,true", screen.stderr)
        skyroom("quit", "SUI")

    def test_a_snapshot_waits_only_for_what_moves(self):
        launch(SUI)
        self.addCleanup(skyroom, "quit", "SUI")
        look = lambda script="": skyroom("eval", "SUI", "--snapshot", script).stdout
        self.assertIn("Count: 1", look("await app.getByRole('button', { name: 'Increment' }).tap()"))
        row = "const { frame: r } = await app.getByRole('button', { name: 'Row 2' }).info(); "
        self.assertIn("Detail 2", look(row + "await app.tap(r.x + r.width / 2, r.y + r.height / 2, { settle: false })"))
        self.assertIn("Row 2", look("""const top = c => objc.send(c, "presentedViewController") ?? c, app_ = objc.send("UIApplication", "sharedApplication");
                                      const find = c => { for (const k of [...objc.send(c, "childViewControllers")]) {
                                        if (objc.send(k, "isKindOfClass:", objc.class("UINavigationController"))) return k; const f = find(k); if (f) return f; } };
                                      objc.send(find(objc.send(objc.send(app_, "keyWindow"), "rootViewController")), "popViewControllerAnimated:", false)"""))

    def test_a_snapshot_that_the_script_prints_is_not_repeated(self):
        launch(SUI)
        self.addCleanup(skyroom, "quit", "SUI")
        look = lambda script: skyroom("eval", "SUI", "--snapshot", script).stdout
        tap = "await app.getByRole('button', { name: 'Increment' }).tap(); "
        for script in ("return app.snapshot()", "return app.snapshot({ all: true })", "console.log(await app.snapshot())"):
            with self.subTest(script):
                screen = look(tap + script)
                self.assertEqual(screen.count("navigationBar:"), 1, screen)
                self.assertNotIn("after the script", screen)
        late = look("console.log(await app.snapshot()); " + tap)
        self.assertEqual(late.count("navigationBar:"), 1, late)
        self.assertRegex(late.split("Snapshot after the script:")[1], r"^\n\(what has changed .*\)\n~ e\d+ button \"Count: 4, Decrement\"")
        for script in (tap, "await app.snapshot(); " + tap, "await app.snapshot(); return 'navigationBar:'"):
            with self.subTest(script):
                self.assertEqual(look(script).split("Snapshot after the script:")[1].count("navigationBar:"), 1)
        reply = skyroom_json("eval", "SUI", "--snapshot", "app.snapshot()")[1]
        self.assertEqual(reply["value"], reply["snapshot"])

    def test_rows_that_only_changed_their_order_are_printed_again(self):
        launch(OVERLAYS)
        self.addCleanup(skyroom, "quit", "Overlays")
        cell = "const cell = n => app.getByText(`Cell ${n}`, { exact: true }); "
        skyroom("eval", "Overlays", "const drag = app.getByRole('button', { name: 'Drag', exact: true }); await app.scrollTo(drag); await drag.tap()")
        screen = skyroom("eval", "Overlays", "--snapshot", cell + "console.log(await app.snapshot()); await cell(1).dragTo(cell(3))").stdout
        self.assertEqual(re.findall(r"Cell \d", screen.partition("Snapshot after the script:")[2]), ["Cell 2", "Cell 3", "Cell 1", "Cell 4"], screen)

    def test_a_last_snapshot_needs_no_return(self):
        launch(SUI)
        self.addCleanup(skyroom, "quit", "SUI")
        for script in ("await app.waitForIdle(); await app.snapshot()", "await app.waitForIdle()\napp.snapshot({ all: true });\n",
                       "if (true) { app.screen(); } await page.snapshot();", "await app.snapshot();", "app.snapshot();"):
            with self.subTest(script):
                run = skyroom("eval", "SUI", script)
                self.assertIn("navigationBar:", run.stdout)
                self.assertEqual(run.stderr, "")
        for script in ("const s = await app.snapshot()", "const s =\n  await app.snapshot()", "app.screen(); // await app.snapshot()"):
            with self.subTest(script):
                run = skyroom("eval", "SUI", script)
                self.assertEqual((run.stdout.count("navigationBar:"), run.stderr, run.returncode), (0, "", 0))

    def test_statuses(self):
        launch(SUI)
        status, reply = skyroom_json("eval", "NoSuchApp", "1")
        self.assertEqual(status, 4)
        self.assertRegex(reply["error"]["message"], r"There are: SUI \(pid \d+\)")
        self.assertEqual(skyroom_json("eval")[0], 2)
        self.assertEqual(skyroom_json("list", "--bogus")[1]["error"]["code"], "usage")
        self.assertEqual(skyroom("nonsense").returncode, 2)
        for wrong in (["eval", "SUI", "--timeout", "abc", "1"], ["logs", "SUI", "-n", "-5"], ["test", "-j", "abc", "x"], ["run", "--bogus"], ["run", ""], ["quit", ""],
                      ["test", "--bogus"], ["skill", "install", "--bogus"], ["webinspector", "--bogus"], ["nonsense"], ["inspect", "SUI", "--set", "1", "hidden=no"]):
            with self.subTest(wrong):
                status, reply = skyroom_json(*wrong)
                self.assertEqual((status, reply["error"]["code"]), (2, "usage"))
        for surplus, says in ((["test", "-d", "iPhone", "Duo", "Some.xctestrun"], 'not Duo and Some.xctestrun. A device with spaces in its name needs quotes: -d "iPhone Duo", usage:'),
                              (["test", "Some.xctestrun", "LoginTests"], "test takes one argument, not Some.xctestrun and LoginTests, usage:"),
                              (["status", "SUI"], "status takes no argument, not SUI, usage:")):
            result = skyroom(*surplus)
            self.assertEqual(result.returncode, 2)
            self.assertIn(says, result.stderr.splitlines()[0])
        self.assertEqual(skyroom_json("webinspector", "NoSuchApp")[0], 4)
        self.assertIn("# Driving iOS and macOS apps", skyroom_json("skill")[1]["text"])
        self.assertIn("skyroom eval <app> --snapshot", skyroom("snapshot", "SUI").stderr)
        overview = skyroom("help").stdout
        self.assertLess(overview.count("\n"), 50)
        self.assertIn("--camera-loop", skyroom("help", "all").stdout)
        self.assertRegex(skyroom("--version").stdout, r"^SkyRoom \d+\.\d+.*, /.*/SkyRoom\.app\n$")
        self.assertEqual(skyroom("help", "state", "save", "--json").stdout, skyroom("state", "save", "--help").stdout)
        open_end, stdin = socket.socketpair()   # as an agent's shell has it
        with open_end, stdin:
            screen = subprocess.run([SANDBOX, "eval", "SUI", "--snapshot"], stdin=stdin, capture_output=True, text=True, timeout=60)
        self.assertIn("button", screen.stdout)
        wrong = skyroom("screenshot", "SUI", "shot.png", "other.png")
        self.assertEqual(wrong.returncode, 2)
        self.assertIn("screenshot [options] <pid | app>", wrong.stderr)
        self.assertIn("--scale <pixels per point>", wrong.stderr)
        self.assertLess(len(wrong.stderr), 800)
        self.assertIn("state restore [options] <app> <name>", skyroom("state", "rename", "SUI").stderr)
        self.assertNotIn("state save", skyroom("state", "restore").stderr)
        self.assertIn("--junit", skyroom("test", "--help").stdout)
        self.assertEqual(skyroom_json("quit", "SUI"), (0, {"quit": True}))
        skyroom("stop")
        self.assertEqual(skyroom_json("eval", "SUI", "1")[0], 3)
        self.assertEqual(skyroom_json("list"), (0, {"apps": []}))
