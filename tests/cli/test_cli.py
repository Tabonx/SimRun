"""skyroom's commands as an agent uses them: launching, time limits, exit statuses and --json (docs/reference.md).

make -j4 core test-apps && python3 -m unittest discover -s tests/cli
"""
import contextlib
import fcntl
import filecmp
import glob
import json
import os
import plistlib
import re
import shutil
import signal
import socket
import stat
import struct
import subprocess
import tempfile
import time
import unittest
from unittest import mock

from skyroom import FAIL_TEST, OVERLAYS, ROOT, SANDBOX, SUI, running, skyroom, skyroom_json


def launch(*args):
    return skyroom_json("run", "--detach", "--headless", "--mute", *args)


def block(app, seconds, call=None):
    """Keeps the app's main thread busy."""
    call = call or f"objc.send('NSThread', 'sleepForTimeInterval:', {seconds})"
    script = subprocess.Popen([SANDBOX, "eval", app, f"console.log('busy'); {call}"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    with script.stdout:
        script.stdout.readline()
    return script


@contextlib.contextmanager
def hanging(pid):
    """The app doesn't answer in here; SkyRoom kills it 2 s after it asked it to quit."""
    os.kill(pid, signal.SIGSTOP)
    try:
        yield
    finally:
        with contextlib.suppress(ProcessLookupError):
            os.kill(pid, signal.SIGCONT)


def alive(pid):
    return subprocess.run(["ps", "-p", str(pid)], capture_output=True).returncode == 0


def tearDownModule():
    skyroom("stop")


class Launching(unittest.TestCase):
    def tearDown(self):
        skyroom("quit", "FailTest")

    def test_refused_script_preserves_previous_video(self):
        with mock.patch.dict(os.environ, SCRIPT_DISABLE="1"):
            self.assertEqual(launch(FAIL_TEST)[0], 0)
        with tempfile.TemporaryDirectory() as folder:
            video = os.path.join(folder, "previous.mp4")
            with open(video, "wb") as file:
                file.write(b"previous")
            done = skyroom("eval", "FailTest", "--video", video, "1")
            self.assertIn("SCRIPT_DISABLE", done.stderr)
            self.assertNotEqual(done.returncode, 0)
            skyroom("quit", "FailTest")
            self.assertEqual(launch(FAIL_TEST)[0], 0)
            with open(video, "rb") as file:
                self.assertEqual(file.read(), b"previous")
            self.assertEqual(skyroom("eval", "FailTest", "--video", video, "1").returncode, 0)
            self.assertGreater(os.path.getsize(video), len(b"previous"))

    def failure(self, code, status, *args):
        got, reply = launch(*args)
        self.assertEqual((reply["error"]["code"], got), (code, status), reply)
        self.assertNotIn("FailTest", running())
        return reply["error"]

    def test_keeps_to_its_limits_when_the_app_hangs(self):
        launch(FAIL_TEST)
        script = block("FailTest", 30)
        self.addCleanup(script.wait)
        start = time.time()
        status, reply = skyroom_json("eval", "FailTest", "--timeout", "1", "--snapshot", "1")
        self.assertEqual((status, reply["error"]["code"]), (5, "timeout"), reply)
        self.assertIn("FailTest hangs", reply["error"]["message"])
        self.assertLess(time.time() - start, 4)
        start = time.time()
        done = skyroom("quit", "FailTest")
        self.assertLess(time.time() - start, 4)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("FailTest hangs", done.stderr)
        self.assertNotIn("FailTest", running())

    def test_quits_in_order_from_a_run_loop_inside_a_block_of_the_main_queue(self):
        launch(FAIL_TEST)
        later = "objc.send('NSDate', 'dateWithTimeIntervalSinceNow:', 30)"
        script = block("FailTest", 30, f"objc.send(objc.send('NSRunLoop', 'mainRunLoop'), 'runUntilDate:', {later})")
        self.addCleanup(script.wait)
        done = skyroom("quit", "FailTest")
        self.assertEqual((done.returncode, done.stderr), (0, ""))
        self.assertNotIn("FailTest", running())

    def test_usable_and_outlives_the_client(self):
        status, app = launch(FAIL_TEST)
        self.assertEqual(status, 0, app)
        self.assertEqual(skyroom("eval", str(app["pid"]), "app.getByText('Still here').isVisible()").stdout, "true\n")
        self.assertEqual(skyroom_json("list")[1]["apps"][0]["profile"], "default")

    def test_runs_in_the_root_folder_as_on_ios(self):
        _, app = launch(FAIL_TEST)
        script = 'objc.send(objc.send("NSFileManager", "defaultManager"), "currentDirectoryPath")'
        self.assertEqual(skyroom("eval", str(app["pid"]), script).stdout, "/\n")

    def test_exits(self):
        error = self.failure("app_exited", 6, FAIL_TEST, "exit", "3")
        self.assertEqual(error["exit"]["status"], 3)
        self.assertIn("FailTest: exit", error["logTail"])

    def test_crashes(self):
        error = self.failure("app_exited", 6, FAIL_TEST, "abort")
        self.assertEqual(error["exit"]["signal"], "SIGABRT")
        self.assertIn(" main + ", "\n".join(error["exit"]["backtrace"]))

    def test_throws(self):
        error = self.failure("app_exited", 6, FAIL_TEST, "exception")
        self.assertIn("uncaught exception", "\n".join(error["logTail"]))

    def test_crashes_while_waited_for(self):
        self.failure("app_exited", 6, "--wait-for", "never", FAIL_TEST, "later")

    def test_says_which_setting_is_wrong(self):
        error = self.failure("launch_failed", 7, "--set", "content-size=large", FAIL_TEST)
        self.assertRegex(error["message"], "no setting content-size; there are .*text-size")

    def test_logs_nothing_but_what_the_app_writes(self):
        launch(FAIL_TEST)
        self.assertEqual(skyroom("logs", "FailTest").stdout, "FailTest: \n")

    def test_says_that_options_go_before_the_app(self):
        done = skyroom("run", "--headless", "--mute", FAIL_TEST, "exit", "--detach", "-p", "other", "-x")
        for option, warned in (("--detach", True), ("-p", True), ("-x", False)):
            self.assertEqual(f"{option} comes after the app" in done.stderr, warned, done.stderr)

    def test_never_draws(self):
        self.failure("timeout", 5, "--timeout", "2", FAIL_TEST, "blank")

    def test_no_such_app(self):
        self.failure("launch_failed", 7, "nowhere.app")

    def test_waited_for_in_vain(self):
        status, reply = launch("--wait-for", "never", "--timeout", "4", FAIL_TEST)
        self.assertEqual((status, reply["error"]["code"]), (5, "timeout"), reply)
        self.assertEqual(reply["error"]["app"]["name"], "FailTest")
        self.assertIn("FailTest", running())

    def test_already_running_and_relaunch(self):
        pid = launch(FAIL_TEST)[1]["pid"]
        status, reply = launch(FAIL_TEST)
        self.assertEqual((status, reply["error"]["code"]), (7, "already_running"))
        status, app = skyroom_json("relaunch", "FailTest", "--wait-for", "Still here")
        self.assertEqual(status, 0, app)
        self.assertNotEqual(app["pid"], pid)

    def test_a_copy_of_the_app_shares_its_data(self):
        launch(FAIL_TEST)
        with tempfile.TemporaryDirectory() as folder:
            copy = shutil.copytree(FAIL_TEST, os.path.join(folder, "Copy.app"))
            status, reply = launch(copy)
            self.addCleanup(skyroom, "quit", str(reply.get("pid")))
            self.assertEqual(status, 7, reply)
            self.assertIn(FAIL_TEST, reply["error"]["message"])

    def test_ends_with_the_process_it_runs_for(self):
        script = subprocess.Popen(["sleep", "600"])
        self.addCleanup(script.kill)
        launch("--while", str(script.pid), FAIL_TEST)
        self.assertEqual(skyroom_json("relaunch", "FailTest")[0], 0)
        self.assertIn("FailTest", running())
        script.kill()
        script.wait()
        status, reply = skyroom_json("eval", "FailTest", "await new Promise(() => {})")
        self.assertEqual(status, 6, reply)
        self.assertIn(f"process {script.pid}, which it ran for, has ended", reply["error"]["message"])
        self.assertEqual(launch("--while", str(script.pid), FAIL_TEST)[0], 2)

    def test_client_goes_away(self):
        client = subprocess.Popen([SANDBOX, "run", "--detach", "--headless", "--wait-for", "never", FAIL_TEST])
        while "FailTest" not in running():
            time.sleep(0.1)
        self.assertEqual(skyroom("eval", "FailTest", "1 + 1").stdout, "2\n")   # now the client waits for its UI
        client.kill()
        client.wait()
        for _ in range(100):
            if "FailTest" not in running():
                return
            time.sleep(0.1)
        self.fail("it is still running")

    def test_client_goes_away_while_the_app_before_quits(self):
        for command in (["relaunch", "FailTest"], ["run", "--detach", "--headless", "--mute", FAIL_TEST]):
            with self.subTest(command[0]):
                pid = launch(FAIL_TEST)[1]["pid"]
                with hanging(pid):
                    self.addCleanup(subprocess.Popen([SANDBOX, "quit", "FailTest"]).wait)
                    time.sleep(0.3)
                    client = subprocess.Popen([SANDBOX, *command])
                    time.sleep(0.3)
                    client.kill()
                    client.wait()
                    self.assertEqual(running(), ["FailTest"])
                while alive(pid):
                    time.sleep(0.05)
                status, reply = launch(FAIL_TEST)
                self.assertEqual(status, 0, reply)
                skyroom("quit", "FailTest")

    def test_in_the_foreground(self):
        self.assertEqual(skyroom("run", "--headless", "--mute", FAIL_TEST, "exit", "3").returncode, 3)


class FirstScript(unittest.TestCase):
    def test_stopped_while_it_loads_the_accessibility_support(self):
        status, reply = launch(FAIL_TEST)
        self.assertEqual(status, 0, reply)
        self.addCleanup(skyroom, "quit", "FailTest")
        status, reply = skyroom_json("eval", "FailTest", "--timeout", "1", "app.ax.elements(); while (true) {}")
        self.assertEqual((status, reply["error"]["code"]), (5, "timeout"), reply)
        status, reply = skyroom_json("eval", "FailTest", "--timeout", "2000", "1 + 1")
        self.assertEqual((status, reply["value"]), (0, 2), reply)
        self.assertRegex(reply["warnings"][0], "seconds.* 33 minutes")
        status, reply = skyroom_json("eval", "FailTest", "--timeout", "20", "(await app.ax.elements()).length")
        self.assertEqual(status, 0, reply)

    def test_two_looks_at_once_see_the_whole_screen(self):
        with mock.patch.dict(os.environ, SCRIPT_AX_FULL="1"):
            status, reply = launch(SUI)
        self.assertEqual(status, 0, reply)
        self.addCleanup(skyroom, "quit", "SUI")
        count = "async () => (await app.ax.elements()).length"
        script = f"const look = {count}; const both = await Promise.all([look(), look()]); await sleep(1500); return [...both, await look()]"
        looks = skyroom_json("eval", "SUI", script)[1]["value"]
        self.assertEqual(len(set(looks)), 1, looks)


class Keyboard(unittest.TestCase):
    def test_a_word_left_in_one_profile_is_still_corrected_in_another(self):
        script = """await app.set({ keyboard: 'software' });
            const field = app.getByRole('textbox').first();
            await field.tap();
            for (let i = 0; i < 20; i++) {
              if (i % 5 === 0) {   // kbd may have started too late for the word before
                for (const name of [...(i ? ['delete', 'delete', 'delete'] : []), ...'Teh']) {
                  await app.getByRole('key', { name, exact: true }).tap();
                }
                await expect(field).toHaveValue('Teh');   // the keyboard takes keys from the start
              }
              if (/ "The" selected/.test(await app.snapshot())) return;
              await sleep(500);
            }
            throw new Error('Teh is not corrected')"""
        for profile in ("keys1", "keys2"):
            with self.subTest(profile):
                self.assertEqual(launch("-p", profile, SUI)[0], 0)
                self.addCleanup(skyroom, "quit", "SUI", "-p", profile)
                done = skyroom("eval", "SUI", "-p", profile, script)
                self.assertEqual(done.returncode, 0, done.stderr)
                skyroom("quit", "SUI", "-p", profile)


class Scripts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        status, reply = launch(FAIL_TEST)
        assert status == 0, reply
        # loads the accessibility support, and has the Objective-C runtime set up all classes: once, but in one go that can
        # take longer than the 3 s a script has to stop
        skyroom("eval", "FailTest", "app.snapshot(); objc.classes('NSProc')")

    @classmethod
    def tearDownClass(cls):
        skyroom("quit", "FailTest")

    def tearDown(self):
        self.assertEqual(skyroom("eval", "FailTest", "1 + 1").stdout, "2\n", "the app is still there and takes scripts")

    def test_stops_scripts_that_never_end(self):
        endless = "{ get x() { while (true) {} } }"
        for source in ("while (true) {}", "while (true) { try { while (true) {} } catch {} }",
                       "const f = async () => { while (true) { await null } }; await f()", "await sleep(1e6)",
                       "while (true) { objc.classes('NSProc') }", "while (true) { try { objc.classes('NSProc') } catch {} }",
                       "while (true) { try { await null; objc.send('NSBundle', 'allFrameworks') } catch {} }",
                       "await sleep(10); try { while (true) { objc.classes('NSProc') } } catch { return 'done' }",
                       f"console.log({endless})", f"return {endless}", f"await sleep(10); throw {endless}"):
            with self.subTest(source):
                start = time.time()
                status, reply = skyroom_json("eval", "FailTest", "--timeout", "0.3", source)
                self.assertEqual((status, reply["error"]["code"]), (5, "timeout"), reply)
                self.assertNotIn("can't be stopped", reply["error"]["message"])
                self.assertLess(time.time() - start, 6)

    def test_stops_with_its_client(self):
        client = subprocess.Popen([SANDBOX, "eval", "FailTest", "globalThis.n = 0; while (true) { n++; await sleep(10) }"])
        time.sleep(1)
        client.kill()
        client.wait()
        time.sleep(1)
        n = skyroom("eval", "FailTest", "n").stdout
        self.assertGreater(int(n), 0)
        time.sleep(0.5)
        self.assertEqual(skyroom("eval", "FailTest", "n").stdout, n)

    def test_films_nothing_where_it_cannot_write(self):
        for path, why in (("/nowhere/a.mp4", "Can't write"), ("/tmp", "is a folder")):
            status, reply = skyroom_json("eval", "FailTest", "--video", path, "globalThis.ran = true")
            self.assertEqual((status, reply["error"]["code"]), (1, "failed"))
            self.assertIn(why, reply["error"]["message"])
        self.assertEqual(skyroom("eval", "FailTest", "typeof ran").stdout, "undefined\n")

    def test_films_a_still_screen_and_a_script_that_fails(self):
        with tempfile.TemporaryDirectory() as folder:
            video = os.path.join(folder, "still.mp4")
            status, reply = skyroom_json("eval", "FailTest", "--video", video, "throw 1")
            self.assertEqual((status, reply["recording"]["frames"]), (1, 1), reply)
            self.assertGreater(os.path.getsize(video), 0)

    def test_saves_the_screen_in_the_folder_of_its_client(self):
        with tempfile.TemporaryDirectory() as folder:
            done = skyroom("eval", "FailTest", "app.screenshot({ path: 'new/screen.png' })", cwd=folder)
            path = os.path.join(os.path.realpath(folder), "new/screen.png")
            self.assertEqual(os.path.realpath(done.stdout.strip()), path, done.stderr)
            with open(path, "rb") as f:
                self.assertEqual(f.read(4), b"\x89PNG")

    def test_saves_a_part_of_the_screen(self):
        with tempfile.TemporaryDirectory() as folder:
            def clip(area):
                return skyroom("eval", "FailTest", f"await app.screenshot({{ path: 'part.png', clip: {area} }}); return app.screen().scale", cwd=folder)
            for area, size in (("{ x: 10, y: 20, width: 30, height: 40 }", (30, 40)), ("{ x: -20, y: -10, width: 30, height: 30 }", (10, 20))):
                scale = float(clip(area).stdout)
                with open(os.path.join(folder, "part.png"), "rb") as f:
                    self.assertEqual(struct.unpack(">II", f.read(24)[16:]), tuple(n * scale for n in size))
            self.assertIn("nothing of the screen is in the clip", clip("{ x: 5000, y: 0, width: 30, height: 30 }").stderr)
            self.assertIn("screenshot takes", clip("{ x: 5, y: 0, width: 30 }").stderr)

    def test_saves_the_screen_at_a_scale(self):
        with tempfile.TemporaryDirectory() as folder:
            def width(scale):
                done = skyroom("eval", "FailTest", f"await app.screenshot({{ path: 'small.png', scale: {scale} }}); return app.screen()", "--json", cwd=folder)
                with open(os.path.join(folder, "small.png"), "rb") as f:
                    return struct.unpack(">I", f.read(20)[16:])[0], json.loads(done.stdout).get("value")
            pixels, screen = width(1)
            self.assertEqual(pixels, screen["width"])
            self.assertEqual(width(99)[0], screen["width"] * screen["scale"])
            for wrong in ("0", "Infinity", "'1'"):
                self.assertIn("screenshot takes", skyroom("eval", "FailTest", f"app.screenshot({{ path: 'x.png', scale: {wrong} }})", cwd=folder).stderr)

    def test_measures_how_long_something_takes(self):
        took = float(skyroom("eval", "FailTest", "const start = performance.now(); await sleep(200); return performance.now() - start").stdout)
        self.assertTrue(200 <= took < 2000, took)

    def test_lists_the_classes_there_are(self):
        self.assertIn("UIButton", skyroom_json("eval", "FailTest", "objc.classes('UIButton')")[1]["value"])

    def test_screenshot_waits_until_nothing_moves_or_says_that_it_does(self):
        self.addCleanup(skyroom, "quit", "SUI")
        for options, moves in (("--clock", "0.2", "--set", "time=9:41"), False), (("--set", "animations=0.1"), True):
            with self.subTest(options=options), tempfile.TemporaryDirectory() as folder:
                skyroom("quit", "SUI")
                self.assertEqual(launch(*options, SUI)[0], 0)
                pushing, pushed = (os.path.join(folder, name) for name in ("pushing.png", "pushed.png"))
                skyroom("eval", "SUI", """
                    const { x, y, width, height } = await app.getByRole('button', { name: 'Row 1', exact: true }).boundingBox();
                    await app.tap(x + width / 2, y + height / 2, { settle: false })""")
                warning = skyroom("screenshot", "SUI", "-o", pushing).stderr
                if moves:
                    self.assertIn("hadn't come to rest", warning)
                    from_script = skyroom("eval", "SUI", f"app.screenshot({{ path: '{pushed}' }})")
                    self.assertEqual((from_script.stdout.strip(), "hadn't come to rest" in from_script.stderr), (pushed, True))
                    self.assertNotIn("moving", skyroom_json("screenshot", "SUI", "--now", "-o", pushing)[1])
                    continue
                self.assertEqual(warning, "")
                self.assertEqual(skyroom("eval", "SUI", "app.getByText('Detail 1').isVisible()").stdout, "true\n")
                skyroom("screenshot", "SUI", pushed)
                self.assertTrue(filecmp.cmp(pushing, pushed, shallow=False))

    def test_says_whose_a_name_is(self):
        self.assertIn("(it is app.waitForIdle)", skyroom("eval", "FailTest", "waitForIdle()").stderr)

    def test_suggests_nothing_for_an_element_without_a_name(self):
        view = "const v = objc.send(objc.send('UIButton', 'alloc'), 'init'); objc.send(v, 'setFrame:', { x: 20, y: 300, width: 90, height: 40 });"
        add = "objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'addSubview:', v);"
        find = "const why = await app.getByText('zq').tap({ timeout: 100 }).catch(String); objc.send(v, 'removeFromSuperview'); return [before, why]"
        status, reply = skyroom_json("eval", "FailTest", f"{view} {add} const before = await app.snapshot(); {find}")
        self.assertEqual(status, 0, reply)
        self.assertRegex(reply["value"][0], r"(?m)^ *e\d+ button$")
        self.assertIn("Nothing on screen has a similar name", reply["value"][1])

    def test_result(self):
        status, reply = skyroom_json("eval", "FailTest", "console.log('a', 1); return { list: [1, null], text: 'x' }")
        self.assertEqual((status, reply), (0, {"console": ["a 1"], "value": {"list": [1, None], "text": "x"}, "warnings": []}))

    def test_throws(self):
        status, reply = skyroom_json("eval", "FailTest", "\nthrow new Error('no')")
        self.assertEqual((status, reply["error"]["code"]), (1, "script_failed"))
        self.assertIn("script.js:2", reply["error"]["message"])

    def test_names_the_methods_there_are_for_one_there_is_not(self):
        for source, there_is in (("app.waitForResponse(5)", "waitForIdle"), ("app.getByText('Still here').hover()", "longPress")):
            with self.subTest(source):
                done = skyroom("eval", "FailTest", source)
                self.assertEqual(done.returncode, 1)
                self.assertRegex(done.stderr, f"has no .* It has: .*{there_is}")

    def test_reports_what_was_not_awaited(self):
        done = skyroom("eval", "FailTest", "app.getByText('Still here').tap(); return 'end'")
        self.assertEqual((done.returncode, done.stdout), (0, "end\n"))
        self.assertIn("tap at script.js:1", done.stderr)
        self.assertIn("was not awaited", done.stderr)

    def test_fails_when_what_was_not_awaited_does(self):
        self.assertEqual(skyroom("eval", "FailTest", "expect(app.getByText('x')).toBeVisible({ timeout: 100 }); return 1").returncode, 1)

    def test_no_script_is_no_success(self):
        for args, stdin in ((["FailTest"], subprocess.DEVNULL), (["FailTest", " "], None)):
            with self.subTest(args):
                done = subprocess.run([SANDBOX, "eval", *args], stdin=stdin, capture_output=True, text=True, timeout=30)
                self.assertEqual((done.returncode, done.stdout), (2, ""), done.stderr)

    def test_changes_a_layer_or_says_why_not(self):
        layer = re.search("#([0-9]+) [(]UITransitionView", skyroom("inspect", "FailTest").stdout)[1]
        self.assertEqual(skyroom_json("inspect", "FailTest", "--set", layer, "opacity=0.5"), (0, {"set": True}))
        self.assertRegex(skyroom("inspect", "FailTest").stdout, f"#{layer} .* alpha=0.5")
        for number, value, why in ((999999, "opacity=1", "no layer 999999"), (layer, "nope=1", "There are hidden, opacity"),
                                   (layer, 'backgroundColor="red"', r"\[red, green, blue, alpha\]")):
            with self.subTest(value):
                status, reply = skyroom_json("inspect", "FailTest", "--set", str(number), value)
                self.assertEqual(status, 1)
                self.assertRegex(reply["error"]["message"], why)

    def test_watching_ends_with_its_reader(self):
        watch = subprocess.Popen([SANDBOX, "inspect", "FailTest", "--watch"], stdout=subprocess.PIPE)
        self.addCleanup(watch.kill)
        watch.stdout.readline()
        watch.stdout.close()
        for look in ("dark", "light"):
            skyroom("eval", "FailTest", f"app.set({{ appearance: '{look}' }})")
        self.assertEqual(watch.wait(timeout=10), 0)

    def test_awaited_together(self):
        done = skyroom("eval", "FailTest", "await Promise.all([app.snapshot(), app.getByText('Still here').text()]); return 1")
        self.assertEqual((done.stdout, done.stderr), ("1\n", ""))


class Exits(unittest.TestCase):
    def test_crash_in_a_script(self):
        launch(FAIL_TEST)
        crash = "objc.send('FailTest', 'abort')"
        status, reply = skyroom_json("eval", "FailTest", crash)
        self.assertEqual((status, reply["error"]["code"]), (6, "app_exited"), reply)
        self.assertIn("SRSend", "\n".join(reply["error"]["exit"]["backtrace"]))
        for command in ("eval", "screenshot"):   # says why it is no longer there
            args = [command, "FailTest"] + (["1"] if command == "eval" else [])
            self.assertEqual(skyroom_json(*args)[0], 6)
        status, reply = skyroom_json("logs", "FailTest", "-n", "5")
        self.assertEqual((status, len(reply["lines"]), reply["exit"]["signal"]), (0, 5, "SIGABRT"))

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


class Skill(unittest.TestCase):
    def test_is_short_and_names_each_reference_file(self):
        skill = os.path.join(ROOT, "skills", "skyroom")
        with open(os.path.join(skill, "SKILL.md")) as f:
            text = f.read()
        self.assertLess(len(text.encode()), 8000)
        self.assertEqual(set(re.findall(r"\]\(reference/([\w.-]+)\)", text)), set(os.listdir(os.path.join(skill, "reference"))))


class Names(unittest.TestCase):
    """an app is known by the same names to every command, also once it has ended"""

    def setUp(self):
        self.directory = tempfile.mkdtemp(prefix="skyroom-names-", dir="/tmp")
        self.addCleanup(shutil.rmtree, self.directory)
        self.first = self.copy("one")

    def copy(self, name):
        app = os.path.join(self.directory, name, "Named.app")
        shutil.copytree(FAIL_TEST, app)
        info = os.path.join(app, "Info.plist")
        subprocess.run(["plutil", "-replace", "CFBundleIdentifier", "-string", f"com.tabonx.skyroom.named.{name}", info], check=True)
        subprocess.run(["plutil", "-replace", "CFBundleDisplayName", "-string", "Named", info], check=True)
        subprocess.run(["codesign", "-s", "-", "-f", app], check=True, capture_output=True)
        self.addCleanup(skyroom, "profiles", "delete", f"com.tabonx.skyroom.named.{name}", "mine")
        return app

    def run_once(self, app):
        status, reply = launch("-p", "mine", app)
        self.assertEqual(status, 0, reply)
        self.assertEqual(skyroom("quit", "Named").returncode, 0)

    def profiles(self, name):
        status, reply = skyroom_json("profiles", name)
        self.assertEqual(status, 0, reply)
        self.assertTrue(all(app["profiles"] == sorted(app["lastUsed"]) for app in reply["apps"]), reply)
        return [{"id": app["id"], "profiles": app["profiles"]} for app in reply["apps"]]

    def test_a_folder_called_like_the_app(self):
        self.run_once(self.first)
        os.mkdir(os.path.join(self.directory, "named"))
        done = skyroom("profiles", "delete", "Named", "mine", cwd=self.directory)
        self.assertEqual((done.returncode, done.stdout), (0, "deleted mine\n"), done.stderr)

    def test_after_skyroom_has_ended(self):
        self.run_once(self.first)
        skyroom("stop")
        for name in ("Named", "named", "com.tabonx.skyroom.named.one", self.first):
            self.assertEqual(self.profiles(name), [{"id": "com.tabonx.skyroom.named.one", "profiles": ["mine"]}])
        self.assertIn("No app \"Nobody\"", skyroom("profiles", "Nobody").stderr)

    def test_a_bundle_that_has_been_deleted(self):
        self.run_once(self.first)
        shutil.rmtree(self.first)
        self.assertEqual(self.profiles("Named"), [{"id": "com.tabonx.skyroom.named.one", "profiles": ["mine"]}])
        skyroom("stop")
        self.assertEqual(self.profiles("Named"), [{"id": "com.tabonx.skyroom.named.one", "profiles": ["mine"]}])

    def test_one_name_of_two_apps(self):
        self.run_once(self.first)
        self.run_once(self.copy("two"))
        skyroom("stop")
        done = skyroom("profiles", "delete", "Named", "mine")
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("com.tabonx.skyroom.named.one, com.tabonx.skyroom.named.two", done.stderr)

    def test_one_name_of_two_apps_that_ran(self):
        second = self.copy("two")
        for restarted in (False, True):
            self.run_once(self.first)
            if restarted:
                skyroom("stop")
            self.run_once(second)
            for command in (["profiles", "delete", "Named", "mine"], ["state", "save", "Named", "-p", "mine", "kept"]):
                with self.subTest(command[0], restarted=restarted):
                    status, reply = skyroom_json(*command)
                    self.assertEqual((status, reply.get("error", {}).get("code")), (4, "ambiguous_app"), reply)
                    for name in "one", "two":
                        self.assertEqual(self.profiles(f"com.tabonx.skyroom.named.{name}")[0]["profiles"], ["mine"])
        launch("-p", "mine", second)
        status, reply = skyroom_json("state", "save", "Named", "kept")
        self.addCleanup(skyroom, "state", "delete", "com.tabonx.skyroom.named.two", "kept")
        skyroom("quit", "Named")
        self.assertEqual((status, reply.get("id")), (0, "com.tabonx.skyroom.named.two"), reply)

    def test_a_relative_path(self):
        self.assertEqual(launch("-p", "mine", self.first)[0], 0)
        self.addCleanup(skyroom, "quit", "com.tabonx.skyroom.named.one")
        for command in "inspect", "quit":
            self.assertEqual(skyroom(command, "one/Named.app", cwd=self.directory).returncode, 0, command)


class WhichRun(unittest.TestCase):
    def tearDown(self):
        for app in skyroom_json("list")[1]["apps"]:
            skyroom("quit", str(app["pid"]))

    def test_a_name_of_two_runs_never_means_one_that_has_ended(self):
        launch("-p", "ended", FAIL_TEST)
        skyroom("quit", "FailTest")
        live = {launch("-p", profile, FAIL_TEST)[1]["pid"] for profile in ("one", "two")}
        for command in (["logs", "FailTest"], ["relaunch", "FailTest"], ["openurl", "FailTest", "failtest://x"], ["notifications", "FailTest", "tap"]):
            with self.subTest(command[0]):
                status, reply = skyroom_json(*command)
                self.assertEqual((status, reply.get("error", {}).get("code")), (4, "ambiguous_app"), reply)
        self.assertEqual({app["pid"] for app in skyroom_json("list")[1]["apps"]}, live)
        self.assertEqual(skyroom_json("logs", "FailTest", "-p", "ended")[1]["exit"]["reason"], "was quit")

    def test_an_ended_run_does_not_show_the_log_of_the_next(self):
        pid = launch(FAIL_TEST, "later")[1]["pid"]
        while str(pid) in skyroom("list").stdout:
            time.sleep(0.1)
        newer = launch(FAIL_TEST)[1]["pid"]
        for ended in (False, True):
            with self.subTest(newer_has_ended=ended):
                status, reply = skyroom_json("logs", str(pid))
                self.assertEqual((status, reply.get("error", {}).get("code")), (1, "no_log"), reply)
                self.assertEqual(reply["error"]["exit"]["signal"], "SIGABRT")
                self.assertIn("FailTest: later", skyroom("crash", str(pid)).stdout)
                self.assertFalse({"log", "logTail"} & set(skyroom_json("eval", str(pid), "1")[1]["error"]))
                lines = skyroom_json("logs", str(newer))[1]["lines"]
                self.assertEqual([line for line in lines if line.startswith("FailTest: ")], ["FailTest: "], lines)
            skyroom("quit", str(newer))


class Interface(unittest.TestCase):
    """what a person's click in the interface asks of the server"""

    def setUp(self):
        skyroom("runtimes")   # starts it
        lines = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout.splitlines()
        self.environment = dict(line.removeprefix("export ").split("=", 1) for line in lines)
        self.addCleanup(skyroom, "profiles", "delete", "dev.cyan.sui", "clicked")
        self.addCleanup(skyroom, "quit", "SUI")

    def send(self, **request):
        connection = socket.socket(socket.AF_UNIX)
        connection.connect(self.environment["SKYROOMD_SOCKET"])
        data = plistlib.dumps(request, fmt=plistlib.FMT_BINARY)
        connection.sendall(struct.pack("=I", len(data)) + data)
        return connection

    def answer(self, connection):
        with connection, connection.makefile("rb") as answer:
            return plistlib.loads(answer.read(struct.unpack("=I", answer.read(4))[0]))

    def ask(self, **request):
        return self.answer(self.send(**request))

    def run_app(self, ask=None, **more):
        return (ask or self.ask)(**{**dict(action="run", detach=True, headless=True, owner="SkyRoom", argv=[SUI], env=[], variables={"AUDIO_MUTE": "1"}, profile="clicked"), **more})

    def defaults(self, script):
        return skyroom("eval", "SUI", f"const d = objc.send('NSUserDefaults', 'standardUserDefaults'); {script}").stdout

    def test_an_owner_behind_a_wrapper(self):
        launching = [SANDBOX, "run", "--detach", "--headless", "--mute", "-p", "clicked", SUI]
        owners = []
        for wrapper in [], ["/usr/bin/lockf", "-k", self.environment["SKYROOMD_SOCKET"] + ".wrapper"]:
            subprocess.run(wrapper + launching, check=True, capture_output=True)
            owners.append(self.ask(action="list")["instances"][0]["owner"])
            skyroom("quit", "SUI")
        self.assertEqual(owners[0], owners[1])

    def test_a_run_replaces_another(self):
        first = self.run_app()
        self.assertEqual(self.run_app()["code"], "already_running")
        second = self.run_app(replaces=first["launchID"])
        self.assertNotIn("error", second)
        self.assertEqual([app["launchID"] for app in self.ask(action="list")["instances"]], [second["launchID"]])
        third = self.ask(action="relaunch", instance=second["launchID"], owner="SkyRoom")   # not the first one again
        self.assertNotIn("error", third)
        skyroom("quit", "SUI")
        self.assertNotIn("error", self.run_app(replaces=third["launchID"]))

    def test_the_app_starts_also_when_the_interface_goes_away(self):
        self.run_app()
        for asked in {"replaces": True}, {"replaces": True, "data": {}}:
            with self.subTest(asked):
                [before] = self.ask(action="list")["instances"]
                self.run_app(self.send, **{**asked, "replaces": before["launchID"]}).close()
                for _ in range(200):
                    apps = [app["launchID"] for app in self.ask(action="list")["instances"]]
                    if apps and apps != [before["launchID"]]:
                        break
                    time.sleep(0.1)
                self.assertEqual(skyroom("eval", "SUI", "1 + 1").stdout, "2\n")

    def test_the_app_goes_on_when_the_interface_goes_away_while_it_waits_for_its_ui(self):
        waiting = self.run_app(self.send, waitFor="app.getByText('never')")
        while not self.ask(action="list")["instances"]:
            time.sleep(0.1)
        self.assertEqual(skyroom("eval", "SUI", "1 + 1").stdout, "2\n")   # now it waits for its UI
        waiting.close()
        self.assertEqual(skyroom("eval", "SUI", "await new Promise(done => setTimeout(done, 1000)); return 2").stdout, "2\n")

    def test_a_profile_that_cannot_be_deleted(self):
        delete = dict(action="profiles", app="dev.cyan.sui", delete=["clicked"])
        self.run_app()
        refused = self.ask(**delete)
        self.assertEqual(refused["deleted"], [])
        self.assertIn("running in clicked", refused.get("error", ""))
        skyroom("quit", "SUI")
        profile = f"{self.environment['SKYROOM_DATA']}/Containers/Data/Profiles/dev.cyan.sui/clicked"
        os.chflags(profile, stat.UF_IMMUTABLE)
        self.addCleanup(lambda: os.path.exists(profile) and os.chflags(profile, 0))
        refused = self.ask(**delete)
        self.assertEqual(refused["deleted"], [])
        self.assertIn("in profile clicked: Operation not permitted", refused.get("error", ""))
        os.chflags(profile, 0)
        self.assertEqual(self.ask(**delete), {"id": "dev.cyan.sui", "deleted": ["clicked"]})

    def test_starts_without_data(self):
        self.run_app()
        self.defaults("objc.send(d, 'setObject:forKey:', 'old', 'probe')")
        self.assertNotIn("error", self.run_app(data={}))
        self.assertEqual(len(running()), 1)
        self.assertEqual(self.defaults("return String(objc.send(d, 'stringForKey:', 'probe'))"), "null\n")

    def test_new_data_ends_only_the_runs_that_may_end(self):
        run = self.run_app()["launchID"]
        self.keep("old")
        for ends in [], ["another"]:
            self.assertEqual(self.run_app(data={"ends": ends})["code"], "already_running")
        self.assertEqual(self.run_app(data={"ends": run})["code"], "usage")
        self.assertEqual([app["launchID"] for app in self.ask(action="list")["instances"]], [run])
        self.assertEqual(self.kept(), "old")
        self.assertNotIn("error", self.run_app(data={"ends": [run]}))
        self.assertEqual(self.kept(), "null")

    def test_nothing_is_lost_for_a_run_that_cannot_start(self):
        before = self.run_app()
        self.defaults("objc.send(d, 'setObject:forKey:', 'old', 'probe')")
        for asked in {"device": "iPhone 1", "data": {}}, {"device": "iPhone 1"}, {"runtime": "1.0", "data": {}}, {"data": {"state": "deleted"}}:
            with self.subTest(asked):
                refused = self.run_app(replaces=before["launchID"], **asked)
                self.assertEqual((refused["code"], "shown" in refused), ("launch_failed", False))
                self.assertEqual([app["launchID"] for app in self.ask(action="list")["instances"]], [before["launchID"]])
                self.assertEqual(self.defaults("return objc.send(d, 'stringForKey:', 'probe')"), "old\n")

    def saved(self, name):
        """a run whose data is saved as `name` and has changed since"""
        run = self.run_app()
        self.keep("saved")
        self.assertEqual(skyroom("state", "save", "SUI", name).returncode, 0)
        self.addCleanup(skyroom, "state", "delete", "dev.cyan.sui", name)
        self.keep("changed")
        return run

    def keep(self, value):
        self.defaults(f"objc.send(d, 'setObject:forKey:', '{value}', 'probe')")

    def kept(self):
        return self.defaults("return String(objc.send(d, 'stringForKey:', 'probe'))").strip()

    def hanging(self):
        [run] = self.ask(action="list")["instances"]
        return hanging(run["pid"])

    def wait_until_replaced(self):
        """until SkyRoom has asked the app to quit for the sake of its data"""
        for _ in range(100):
            refused = self.run_app()
            self.assertEqual(refused.get("code"), "already_running")
            if "is being replaced" in refused["error"]:
                return
            time.sleep(0.02)
        self.fail(refused["error"])

    def test_a_profile_is_held_until_the_run_with_other_data_has_started(self):
        self.saved("held")
        for data, has in ({}, "null"), ({"state": "held"}, "saved"):
            with self.subTest(data):
                with self.hanging():
                    first = self.run_app(self.send, data=data)
                    self.wait_until_replaced()
                    self.assertEqual(self.run_app(data={})["code"], "already_running")
                    self.assertIn("is being replaced", skyroom("run", "--headless", "--mute", "-p", "clicked", SUI).stderr)
                    self.assertEqual(skyroom_json("state", "restore", "dev.cyan.sui", "held", "-p", "clicked")[1]["error"]["code"], "failed")
                    self.assertEqual(skyroom("profiles", "delete", "dev.cyan.sui", "clicked").returncode, 1)
                app = self.answer(first)
                self.assertNotIn("error", app)
                self.assertEqual([run["launchID"] for run in self.ask(action="list")["instances"]], [app["launchID"]])
                self.assertEqual(self.kept(), has)
                self.assertTrue(os.path.isdir(os.path.join(self.environment["SKYROOM_DATA"], "Containers/Data/Profiles/dev.cyan.sui/clicked/Documents")))
                self.keep("changed")

    def test_restore_by_path_uses_the_running_profile(self):
        self.saved("by-path")
        status, reply = skyroom_json("state", "restore", SUI, "by-path")
        self.assertEqual((status, reply.get("profile")), (0, "clicked"), reply)
        self.assertNotIn("error", self.run_app())
        self.assertEqual(self.kept(), "saved")
        self.assertEqual(launch("-p", "other", SUI)[0], 0)
        self.addCleanup(skyroom, "profiles", "delete", SUI, "other")
        self.addCleanup(skyroom, "quit", SUI, "-p", "other")
        status, reply = skyroom_json("state", "restore", SUI, "by-path")
        self.assertEqual(status, 4, reply)
        self.assertEqual(reply["error"]["code"], "ambiguous_app")

    def test_a_profile_is_held_until_a_state_is_restored(self):
        self.saved("held")
        with self.hanging():
            restore = self.send(action="state", do="restore", app="dev.cyan.sui", name="held", profile="clicked")
            self.wait_until_replaced()
        self.assertEqual(self.answer(restore)["name"], "held")
        self.assertEqual(skyroom_json("state", "restore", "nowhere", "held", "-p", "clicked")[1]["error"]["code"], "no_such_app")
        self.assertNotIn("error", self.run_app())
        self.assertEqual(self.kept(), "saved")

    def test_the_data_stays_if_the_run_is_given_up_or_its_state_goes(self):
        self.saved("given up")
        with self.hanging():
            client = self.run_app(self.send, data={}, owner="an agent")
            self.wait_until_replaced()
            client.close()
            self.ask(action="list")   # answered after the server has seen the client go
        self.assertNotIn("error", self.run_app())
        self.assertEqual(self.kept(), "changed")
        with self.hanging():
            client = self.run_app(self.send, data={"state": "given up"})
            self.wait_until_replaced()
            self.assertEqual(skyroom("state", "delete", "dev.cyan.sui", "given up").returncode, 0)
        self.assertEqual(self.answer(client)["code"], "launch_failed")
        self.assertNotIn("error", self.run_app())
        self.assertEqual(self.kept(), "changed")

    def test_a_build_that_cannot_be_copied_ends_nothing(self):
        with tempfile.TemporaryDirectory() as folder:
            app = shutil.copytree(SUI, os.path.join(folder, f"Device{os.getpid()}.app"))
            subprocess.run(["vtool", "-set-build-version", "ios", "17.0", "26.0", "-replace", "-output", os.path.join(app, "SUI"), os.path.join(SUI, "SUI")],
                           check=True, capture_output=True)
            os.makedirs(os.path.join(app, "Frameworks", "Empty.framework"))
            before = self.run_app()
            self.keep("old")
            for asked in {"data": {}}, {"replaces": before["launchID"]}:
                with self.subTest(asked):
                    self.assertIn("Couldn't make a copy", self.run_app(argv=[app], **asked)["error"])
                    self.assertEqual([run["launchID"] for run in self.ask(action="list")["instances"]], [before["launchID"]])
                    self.assertEqual(self.kept(), "old")
        for left in glob.glob(os.path.expanduser(f"~/Library/Caches/com.tabonx.*skyroom*/DeviceBuilds/Device{os.getpid()}-*")):
            os.rmdir(left)

    def test_a_profile_has_one_run_whatever_the_case_of_its_name(self):
        self.run_app()
        self.assertEqual(self.run_app(profile="Clicked")["code"], "already_running")
        skyroom("quit", "SUI")
        self.assertEqual(self.run_app(profile="Clicked")["profile"], "clicked")

    def test_a_state_replaces_the_groups_it_has_and_the_app_made(self):
        self.run_app()
        skyroom("quit", "SUI")
        self.assertEqual(skyroom("state", "save", "dev.cyan.sui", "groups", "-p", "clicked").returncode, 0)
        self.addCleanup(skyroom, "state", "delete", "dev.cyan.sui", "groups")
        data = self.environment["SKYROOM_DATA"]
        now, saved = os.path.join(data, "Containers/Shared/AppGroup"), os.path.join(data, "States/dev.cyan.sui/groups/iOS/Groups")

        def group(folder, name, creator, content):
            path = os.path.join(folder, name)
            os.makedirs(path)
            self.addCleanup(shutil.rmtree, path, True)
            with open(os.path.join(path, ".com.apple.mobile_container_manager.metadata.plist"), "wb") as file:
                plistlib.dump({"MCMMetadataIdentifier": name, "MCMMetadataCreator": creator}, file)
            with open(os.path.join(path, content), "w", encoding="utf-8"):
                return path
        shared, own, other = [group(now, name, creator, "old") for name, creator in
                              [("group.shared", "dev.other"), ("group.own", "dev.cyan.sui"), ("group.other", "dev.other")]]
        group(saved, "group.shared", "dev.cyan.sui", "new")
        done = skyroom("state", "restore", "dev.cyan.sui", "groups", "-p", "default")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([[name for name in os.listdir(path) if name[0] != "."] for path in (shared, own, other)], [["new"], [], ["old"]])

    def test_save_with_a_busy_keychain(self):
        self.saved("busy")
        shared = os.path.join(self.environment["SKYROOM_DATA"], "Containers/Data/Profiles/dev.cyan.sui/clicked/Library/SkyRoom/Shared/iOS")
        with open(os.path.join(shared, "Library/Keychains/skyroom-keychain.plist.lock"), "r+") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            done = subprocess.run([SANDBOX, "state", "save", "SUI", "busy"], capture_output=True, text=True, timeout=3)
            self.assertNotEqual(done.returncode, 0)
            self.assertIn("busy", done.stderr)
        self.assertEqual(self.kept(), "changed")
        self.assertEqual(skyroom("state", "restore", "SUI", "busy").returncode, 0)
        self.assertNotIn("error", self.run_app())
        self.assertEqual(self.kept(), "saved")
        self.assertEqual(skyroom("state", "save", "SUI", "busy").returncode, 0)

    def test_a_keychain_file_that_cannot_be_read_keeps_the_data(self):
        self.saved("whole")
        data = self.environment["SKYROOM_DATA"]
        note, keychain = os.path.join(data, "Containers/Data/Application/dev.cyan.sui/Documents/note"), os.path.join(data, "Library/Keychains/skyroom-keychain.plist")
        for path in note, keychain:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            self.addCleanup(os.remove, path)
            with open(path, "w", encoding="utf-8") as file:
                file.write("no list")
        self.assertIn("keychain", skyroom("state", "restore", "dev.cyan.sui", "whole", "-p", "default").stderr)
        self.assertTrue(os.path.exists(note))
        with open(os.path.join(data, "States/dev.cyan.sui/whole/iOS/Keychain.plist"), "wb") as file:
            plistlib.dump([{"class": "genp", "creator": "dev.cyan.sui"}], file)
        with open(keychain, "wb") as file:
            plistlib.dump({"version": 1, "items": [{"class": "genp", "creator": "dev.other"}]}, file)
        os.chmod(keychain, 0)
        self.assertIn("keychain", skyroom("state", "restore", "dev.cyan.sui", "whole", "-p", "default").stderr)
        self.assertTrue(os.path.exists(note))
        os.chmod(keychain, 0o600)
        with open(keychain, "rb") as file:
            self.assertEqual([item["creator"] for item in plistlib.load(file)["items"]], ["dev.other"])

    def test_notes_the_build(self):
        started = self.run_app()["started"].replace(microsecond=0)
        file = os.path.join(os.path.dirname(self.environment["SKYROOMD_LOG"]), "builds", "dev.cyan.sui.plist")
        for _ in range(100):
            with contextlib.suppress(FileNotFoundError), open(file, "rb") as builds:
                if {os.path.realpath(path): ran for path, ran in plistlib.load(builds).items()}.get(os.path.realpath(SUI)) == started:
                    return
            time.sleep(0.1)
        self.fail(f"{file} doesn't have the launch at {started}")


class Server(unittest.TestCase):
    def test_gives_way_to_another_version_once_nothing_runs_in_it(self):
        self.gives_way()

    def test_gives_way_to_one_whose_server_was_the_app_itself(self):
        def put_outside(app):
            nested = os.path.join(app, "Contents", "Helpers", "SkyRoom.app")
            os.replace(os.path.join(nested, "Contents", "MacOS", "SkyRoom"), os.path.join(app, "Contents", "MacOS", "SkyRoom"))
            shutil.rmtree(nested)
        self.gives_way(put_outside)

    def test_is_no_child_of_the_client_that_starts_it_and_logs_a_sigterm(self):
        skyroom("stop")
        client = subprocess.Popen([SANDBOX, "run", "--headless", "--mute", "-p", "no-child", SUI], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.addCleanup(client.wait)
        self.addCleanup(client.kill)
        deadline = time.time() + 30
        while (status := skyroom_json("status")[1]).get("appCount") != 1:
            self.assertLess(time.time(), deadline)
            time.sleep(0.1)
        self.assertIsNone(client.poll())
        parent = subprocess.run(["ps", "-o", "ppid=", "-p", str(status["pid"])], capture_output=True, text=True).stdout
        self.assertEqual(parent.strip(), "1")
        os.kill(status["pid"], signal.SIGTERM)
        client.wait(30)
        environment = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout
        with open(re.search(r"SKYROOMD_LOG=(\S+)", environment)[1], errors="replace") as log:
            self.assertIn("[skyroomd] stopped by SIGTERM", log.read())

    def test_a_build_is_an_app_of_its_own(self):
        with open(os.path.join(ROOT, "resources", "Info.plist"), "rb") as file:
            installed = plistlib.load(file)
        for app, suffix in ("SkyRoom.app", ""), ("SkyRoom.app/Contents/Helpers/SkyRoom.app", ".server"):
            with open(os.path.join(ROOT, "build", app, "Contents", "Info.plist"), "rb") as file:
                info = plistlib.load(file)
            self.assertEqual((info["CFBundleIdentifier"], info["CFBundleName"]), ("com.tabonx.dev.skyroom" + suffix, "SkyRoom Dev"))
            self.assertFalse(info["CFBundleIdentifier"].startswith(installed["CFBundleIdentifier"]))

    def kinds(self):
        """SkyRooms called One, Two and, another version, Two: their skyroom with SKYROOMD_SOCKET, and the default sockets of One and Two"""
        directory = tempfile.mkdtemp(prefix="skyroom-cli-", dir="/tmp")
        self.addCleanup(shutil.rmtree, directory)
        folders = {kind: f"SkyRoomCheck{kind}{os.getpid()}" for kind in ("One", "Two")}
        for folder in folders.values():
            for parent in "Developer", "Logs":
                self.addCleanup(shutil.rmtree, os.path.expanduser(f"~/Library/{parent}/{folder}"), ignore_errors=True)
        sockets = {kind: os.path.expanduser(f"~/Library/Developer/{folder}/skyroomd.sock") for kind, folder in folders.items()}
        sockets["third"] = os.path.join(directory, "s.sock")
        tools = []
        for kind in "One", "Two", "Two":
            app, environment = self.copy(lambda app: self.rename(app, f"SkyRoom Check {kind} {os.getpid()}"))
            environment = {k: v for k, v in environment.items() if k not in ("SKYROOMD_SOCKET", "SKYROOMD_LOG", "SKYROOM_SERVER")}
            environment["SKYROOM_DATA"] = os.path.join(directory, "data")
            tools.append(lambda *args, socket=None, app=app, environment=environment: subprocess.run(
                [os.path.join(app, "Contents", "Helpers", "skyroom"), *args], capture_output=True, text=True,
                env={**environment, **({"SKYROOMD_SOCKET": socket} if socket else {})}))
            tools[-1].app, tools[-1].environment = app, environment
        for path in sockets.values():
            self.addCleanup(self.end, path)
        return tools, sockets

    def server_at(self, path):
        """(pid, app) of what serves it, however it got there"""
        with socket.socket(socket.AF_UNIX) as s:
            if s.connect_ex(path):
                return None
            pid = s.getsockopt(0, 2)   # SOL_LOCAL, LOCAL_PEERPID
        command = subprocess.run(["ps", "-o", "command=", "-p", str(pid)], capture_output=True, text=True).stdout
        return pid, os.path.realpath(command.partition("/Contents/")[0])

    def end(self, path):
        server = self.server_at(path)
        if server:
            os.kill(server[0], signal.SIGTERM)
        self.gone(path)

    def gone(self, path):
        for _ in range(200):
            if not self.server_at(path) and not self.is_served(path):
                return
            time.sleep(0.05)
        self.fail(f"{self.server_at(path) or path} is still there")

    def is_served(self, path):
        """whether a server holds its lock, which it does until it has exited"""
        try:
            with open(f"{path}.serving", "a") as lock:
                fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except FileNotFoundError:
            return False
        except BlockingIOError:
            return True
        return False

    def serve(self, tool, path):
        subprocess.run(["sh", "-c", '"$0" --serve > /dev/null 2>&1 &', os.path.join(tool.app, "Contents", "MacOS", "SkyRoom")],
                       env={**tool.environment, "SKYROOMD_SOCKET": path}, check=True)
        for _ in range(600):
            server = self.server_at(path)
            if server:
                return server
            time.sleep(0.05)
        self.fail(f"no server at {path}")

    def test_what_a_skyroom_may_do_depends_on_the_socket(self):
        (one, two, newer), sockets = self.kinds()

        def given(place):
            return None if place == "Two" else sockets[place]

        def serving():
            return [place for place, path in sockets.items() if self.server_at(path)]

        for place, starts in ("Two", True), ("One", False), ("third", True):
            with self.subTest(place, server=None):
                done = two("runtimes", socket=given(place))
                if starts:
                    self.assertEqual((done.returncode, self.server_at(sockets[place])[1]), (0, two.app))
                    self.assertEqual(serving(), [place])
                else:
                    self.assertEqual(done.returncode, 3)
                    self.assertIn("isn't running", done.stderr)
                    self.assertEqual(serving(), [])
                self.end(sockets[place])
        for place, other, replaces in ("Two", one, True), ("One", newer, False), ("third", one, False), ("third", newer, True):
            path = sockets[place]
            with self.subTest(place, server=other.app, same_kind=other is newer):
                server = self.serve(other, path)
                done = other("run", "--detach", "--headless", "--mute", SUI, socket=path)
                self.assertEqual(done.returncode, 0, done.stderr)
                for step in "in use", "idle":
                    self.assertEqual(two("runtimes", socket=given(place)).returncode, 0, step)
                    status = json.loads(two("status", "--json", socket=given(place)).stdout)
                    status["app"] = os.path.realpath(status["app"])
                    if step == "idle" and replaces:
                        self.assertEqual((status["app"], self.server_at(path)[1]), (two.app, two.app))
                    else:
                        self.assertEqual(((status["pid"], status["app"]), self.server_at(path)), (server, server), step)
                    self.assertEqual(serving(), [place])
                    if step == "in use":
                        self.assertEqual(two("quit", "SUI", socket=given(place)).returncode, 0)
                self.assertEqual(two("stop", socket=given(place)).stdout, "stopped\n")
                self.gone(path)
            self.end(path)

    def test_leaves_the_server_of_another_kind_alone(self):
        """without a socket of its own, as an installed SkyRoom and a build are used, and with the other's from Copy for Agent"""
        (one, two, _), sockets = self.kinds()
        self.assertEqual((one("runtimes").stderr, two("runtimes").stderr), ("", ""))
        mine, others = self.server_at(sockets["Two"]), self.server_at(sockets["One"])
        self.assertEqual((mine[1], others[1]), (two.app, one.app))
        self.assertEqual(two("runtimes", socket=sockets["One"]).returncode, 0)
        self.assertEqual((self.server_at(sockets["Two"]), self.server_at(sockets["One"])), (mine, others))
        one("stop")
        self.gone(sockets["One"])
        folder = os.path.dirname(sockets["One"])
        os.symlink(folder, os.path.join(two.environment["SKYROOM_DATA"], "link"))
        for path in sockets["One"], folder.replace("SkyRoom", "skyroom") + "//skyroomd.sock", os.path.join(two.environment["SKYROOM_DATA"], "link", "skyroomd.sock"):
            for command in ["runtimes"], ["run", "--detach", "--headless", "--mute", SUI], ["profiles"], ["relaunch", "SUI"]:
                done = two(*command, socket=path)
                self.assertEqual((done.returncode, "its own skyroom" in done.stderr), (3, True), (path, command, done.stderr))
            self.assertFalse(json.loads(two("status", "--json", socket=path).stdout)["running"])
        two.environment["SKYROOM_SERVER"] = "/nowhere/SkyRoom.app/Contents/MacOS/SkyRoom"   # so that nothing opens
        self.assertEqual(two("hub", socket=sockets["One"]).returncode, 3)
        del two.environment["SKYROOM_SERVER"]
        self.assertIsNone(self.server_at(sockets["One"]))
        one("stop")
        self.assertEqual(self.server_at(sockets["Two"]), mine)
        self.assertEqual(one("runtimes").returncode, 0)
        self.assertEqual(self.server_at(sockets["One"])[1], one.app)

    def rename(self, app, name):
        subprocess.run(["plutil", "-replace", "CFBundleName", "-string", name, os.path.join(app, "Contents", "Info.plist")], check=True)
        subprocess.run(["codesign", "-f", "-s", "-", app], check=True, capture_output=True)

    def test_an_older_one_that_is_in_use_carries_on(self):
        directory = tempfile.mkdtemp(prefix="skyroom-cli-", dir="/tmp")
        self.addCleanup(shutil.rmtree, directory)
        contents = os.path.join(directory, "SkyRoom.app", "Contents")
        server, tool = os.path.join(contents, "MacOS", "SkyRoom"), os.path.join(contents, "Helpers", "skyroom")
        for path in server, tool:
            os.makedirs(os.path.dirname(path))
        shutil.copy(os.path.join(ROOT, "build", "tests", "oldserver"), server)
        with open(tool, "w", encoding="utf-8") as file:
            file.write('#!/bin/sh\necho "skyroom: unknown command $1" >&2\nexit 2\n')
        os.chmod(tool, 0o755)
        address = os.path.join(directory, "s.sock")
        older = subprocess.Popen([server, address], stdout=subprocess.PIPE, text=True)
        try:
            self.assertEqual(older.stdout.readline(), "ready\n")
            lines = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout.splitlines()
            environment = dict(line.removeprefix("export ").split("=", 1) for line in lines)
            environment = {**os.environ, **environment, "SKYROOMD_SOCKET": address}
            done = subprocess.run([os.path.join(ROOT, "build", "bin", "skyroom"), "runtimes"], env=environment, capture_output=True, text=True)
            self.assertEqual((done.returncode, done.stderr), (2, "skyroom: unknown command runtimes\n"))
        finally:
            older.kill()
            printed = older.communicate()[0]
        self.assertIn("retire", [json.loads(line)["action"] for line in printed.splitlines()])

    def copy(self, change=lambda app: None):
        """another SkyRoom.app for the sandbox, and its environment"""
        skyroom("stop")
        directory = tempfile.mkdtemp(prefix="skyroom-cli-", dir="/tmp")
        self.addCleanup(shutil.rmtree, directory)
        app = os.path.join(os.path.realpath(directory), "SkyRoom.app")
        subprocess.run(["ditto", os.path.join(ROOT, "build", "SkyRoom.app"), app], check=True)
        change(app)
        lines = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout.splitlines()
        environment = dict(line.removeprefix("export ").split("=", 1) for line in lines)
        return app, {**os.environ, **environment, "SKYROOM_SERVER": os.path.join(app, "Contents", "MacOS", "SkyRoom")}

    def gives_way(self, change=lambda app: None):
        older, environment = self.copy(change)
        subprocess.run([os.path.join(older, "Contents", "Helpers", "skyroom"), "run", "--detach", "--headless", "--mute", SUI],
                       env=environment, check=True, capture_output=True)
        before = skyroom_json("status")[1]
        self.assertEqual((os.path.realpath(before["app"]), before["appCount"]), (older, 1))
        self.assertEqual(skyroom("eval", "SUI", "1 + 1").stdout, "2\n")
        self.assertEqual(skyroom_json("quit", "SUI")[0], 0)
        skyroom("runtimes")
        after = skyroom_json("status")[1]
        self.assertEqual(os.path.realpath(after["app"]), os.path.realpath(os.path.join(ROOT, "build", "SkyRoom.app")))
        self.assertNotEqual(after["pid"], before["pid"])

    def test_starts_a_new_log_when_it_has_grown_large(self):
        skyroom("stop")
        environment = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout
        log = re.search("SKYROOMD_LOG=(.*)", environment)[1]
        self.addCleanup(os.remove, log + ".old")
        with open(log, "a", encoding="utf-8") as file:
            file.write("old\n" * (3 << 20))
        skyroom("runtimes")
        self.assertLess(os.path.getsize(log), 1 << 20)
        self.assertGreater(os.path.getsize(log + ".old"), 10 << 20)

    def test_stays_the_only_one_while_it_takes_no_more_connections(self):
        skyroom("runtimes")   # starts it
        pid = skyroom_json("status")[1]["pid"]
        environment = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout
        path = re.search("SKYROOMD_SOCKET=(.*)", environment)[1]
        waiting = []
        os.kill(pid, signal.SIGSTOP)
        try:
            with self.assertRaises(ConnectionRefusedError):
                while len(waiting) < 1000:
                    waiting.append(socket.socket(socket.AF_UNIX))
                    waiting[-1].connect(path)
            clients = [subprocess.Popen([SANDBOX, *command], stdout=subprocess.PIPE, text=True)
                       for command in (["status", "--json"], ["runtimes"])]   # which would start one
            time.sleep(2)
            self.assertEqual([client.poll() for client in clients], [None, None])
        finally:
            os.kill(pid, signal.SIGCONT)
            for connection in waiting:
                connection.close()
        self.assertEqual(json.loads(clients[0].communicate(timeout=30)[0])["pid"], pid)
        clients[1].communicate(timeout=30)
        self.assertEqual(skyroom_json("status")[1]["pid"], pid)

    def test_starts_without_the_shells_variables_and_folder(self):
        skyroom("stop")
        skyroom("runtimes", env={**os.environ, "SKYROOM_APP_IDLE": "1234", "API_TOKEN": "a-secret"})
        pid = skyroom_json("status")[1]["pid"]
        shown = subprocess.run(["ps", "-Eww", "-o", "command=", "-p", str(pid)], capture_output=True, text=True, check=True).stdout
        self.assertTrue("SKYROOM_APP_IDLE=1234" in shown)
        self.assertFalse("a-secret" in shown)
        folder = subprocess.run(["lsof", "-a", "-d", "cwd", "-p", str(pid), "-Fn"], capture_output=True, text=True, check=True).stdout
        self.assertEqual(folder.splitlines()[-1], "n/")

    def test_opens_the_interface_without_the_shells_variables(self):
        directory = tempfile.mkdtemp(prefix="skyroom-cli-", dir="/tmp")
        self.addCleanup(shutil.rmtree, directory)
        contents, got = os.path.join(directory, "Stub.app", "Contents"), os.path.join(directory, "got")
        program = os.path.join(contents, "MacOS", "SkyRoom")
        os.makedirs(os.path.dirname(program))
        with open(os.path.join(contents, "Info.plist"), "wb") as file:
            plistlib.dump({"CFBundleExecutable": "SkyRoom", "CFBundleIdentifier": f"com.tabonx.skyroom.stub{os.getpid()}", "LSBackgroundOnly": True}, file)
        with open(program, "w", encoding="utf-8") as file:
            file.write(f"#!/bin/sh\nenv > {got}.partial\nmv {got}.partial {got}\n")
        os.chmod(program, 0o755)
        ours = {"SKYROOMD_SOCKET": os.path.join(directory, "s.sock"), "SKYROOM_DATA": directory, "SKYROOM_SERVER": program}
        subprocess.run([os.path.join(ROOT, "build", "bin", "skyroom"), "hub"], check=True,
                       env={**ours, "HOME": "/nowhere", "SKYROOM_DEVICE": "iPhone 18 Pro", "API_TOKEN": "secret"})
        deadline = time.monotonic() + 30
        while not os.path.exists(got) and time.monotonic() < deadline:
            time.sleep(0.1)
        with open(got, encoding="utf-8") as file:
            environment = dict(line.rstrip("\n").split("=", 1) for line in file if "=" in line)
        self.assertEqual({name: environment.get(name) for name in ours}, ours)
        self.assertEqual(environment["HOME"], os.path.expanduser("~"))
        self.assertNotIn("API_TOKEN", environment)
        self.assertNotIn("SKYROOM_DEVICE", environment)


if __name__ == "__main__":
    unittest.main()
