"""`skyroom eval`: what a script gives, prints and leaves behind, and how it is stopped."""
import filecmp
import json
import os
import re
import struct
import subprocess
import tempfile
import time
import unittest
from unittest import mock

from skyroom import FAIL_TEST, OVERLAYS, SANDBOX, SUI, launch, skyroom, skyroom_json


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

    def test_a_failure_is_told_below_the_snapshot(self):
        for script, error in (("console.log('so far'); throw new Error('wrong')", "Error: wrong\n    at script.js:1:39"),
                              ("await sleep(1e6)", "The script timed out after 1 s\n    waiting for sleep at script.js:1:12")):
            with self.subTest(script):
                run = subprocess.run([SANDBOX, "eval", "FailTest", "--snapshot", "--timeout", "1", script], stdout=subprocess.PIPE,
                                     stderr=subprocess.STDOUT, text=True, timeout=60)
                self.assertRegex(run.stdout, rf'Snapshot after the script failed:\ne\d+ text "Still here"\n{re.escape(error)}\n$')

    def test_a_failure_tells_what_had_reached_the_app(self):
        tap, missing = "await app.getByText('Still here').tap();", "await app.getByText('Nope').tap({ timeout: 100 })"
        tapped = "getByText('Still here').tap()"
        for script, last, told in (("throw 1", None, None),
                                   (missing, None, None),
                                   ("await app.type('abc')", None, None),
                                   ("await app.getByText('Still here').activate()", None, None),
                                   ("await system.addMedia('/nowhere.png')", ["system.perform('addmedia')"], ": system.perform('addmedia')"),
                                   (f"{tap} {missing}", [tapped], f": {tapped}"),
                                   (f"{tap} await sleep(1e6)", [tapped], f": {tapped}"),
                                   (f"{tap} while (true) {{}}", [tapped], f": {tapped}"),
                                   ("await app.longPress(200, 300, { duration: 1e6 })", ["app.longPress(200, 300)"], ": app.longPress(200, 300)"),
                                   (f"await Promise.all([app.waitForOpenedURL('x', {{ timeout: 1000 }}), app.getByText('Still here').tap()])", [tapped], f": {tapped}"),
                                   ("for (let x = 1; x < 6; x++) { await app.tap(x, 300) } throw 1", [f"app.tap({x}, 300)" for x in (3, 4, 5)],
                                    ", the last 3 of 5: app.tap(3, 300); app.tap(4, 300); app.tap(5, 300)")):
            with self.subTest(script):
                failed = skyroom("eval", "FailTest", "--timeout", "3", script)
                self.assertNotEqual(failed.returncode, 0)
                self.assertRegex(failed.stderr, rf"\nAlready sent to the app{re.escape(told)}\n$" if told else r"^(?![\s\S]*Already sent)")
                reply = skyroom_json("eval", "FailTest", "--timeout", "3", script)[1]
                self.assertEqual(reply.get("sent", {}).get("last"), last, reply)
        self.assertEqual(skyroom("eval", "FailTest", tap).stderr, "")
        self.assertNotIn("sent", skyroom_json("eval", "FailTest", tap)[1])

    def test_a_failure_never_tells_the_text_typed(self):
        field = ("const f = objc.send(objc.send('UITextField', 'alloc'), 'init'); objc.send(f, 'setFrame:', { x: 20, y: 300, width: 200, height: 40 });"
                 "objc.send(f, 'setSecureTextEntry:', true); objc.send(f, 'setAccessibilityIdentifier:', 'secret');"
                 "objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'addSubview:', f);")
        for action, told in (("fill('hunter2')", "fill(…)"), ("type('hunter2\\n')", "type(…)"), ("press('h')", "press(…)"), ("press('Shift+H')", "press(…)"),
                             ("press('Enter')", 'press("Enter")'), ("press(c)", "press(…)"), ("type(c)", "type(…)")):
            with self.subTest(action):
                characters = "hunter2" if "(c)" in action else "h"
                script = f"{field} for (const c of '{characters}') {{ await app.getByTestId('secret').{action} }} objc.send(f, 'removeFromSuperview'); throw 'no'"
                reply = skyroom_json("eval", "FailTest", script)[1]
                self.assertEqual(reply.get("sent"), {"count": 1, "last": [f"getByTestId('secret').{told}"]}, reply)

    def test_a_failure_tells_of_text_that_got_there_in_part(self):
        script = ("const f = objc.send(objc.send('UITextField', 'alloc'), 'init'); objc.send(f, 'setFrame:', { x: 20, y: 300, width: 200, height: 40 });"
                  "objc.send(f, 'setAccessibilityIdentifier:', 'code'); objc.send(f, 'addTarget:action:forControlEvents:', f, 'resignFirstResponder', 1 << 17);"
                  "objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'addSubview:', f);"
                  "const why = await app.getByTestId('code').type('12').catch(String); console.log(objc.send(f, 'text'), why); objc.send(f, 'removeFromSuperview'); throw 1")
        reply = skyroom_json("eval", "FailTest", script)[1]
        self.assertEqual(reply["console"], ["1 Error: type: no text input has keyboard focus"])
        self.assertEqual(reply["sent"]["last"], ["getByTestId('code').type(…)"])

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

    def test_films_a_touch_that_changes_nothing(self):
        with tempfile.TemporaryDirectory() as folder:
            sheet, bmp = os.path.join(folder, "touch.png"), os.path.join(folder, "touch.bmp")
            status, reply = skyroom_json("eval", "FailTest", "--sheet", sheet, "await app.swipe(100, 700, 300, 700, { duration: 300 }); return app.screen().width")
            self.assertEqual(status, 0, reply)
            self.assertGreaterEqual(reply["recording"]["seconds"], 0.5, "the swipe, and the fading after it")
            self.assertGreaterEqual(reply["recording"]["frames"], 20)
            subprocess.run(["sips", "-s", "format", "bmp", sheet, "--out", bmp], check=True, capture_output=True)
            with open(bmp, "rb") as file:
                data = file.read()
        start, (width, height), bits = struct.unpack_from("<I", data, 10)[0], struct.unpack_from("<ii", data, 18), struct.unpack_from("<H", data, 28)[0]

        def marked(x):
            """in which of the stills of the first row, 240 pixels wide, the finger is there"""
            row, scale = 26 + int(700 * 240 / reply["value"]), 240 / reply["value"]
            line = start + (row if height < 0 else height - 1 - row) * ((width * bits + 31) // 32 * 4)
            colors = [data[line + int(8 + 248 * i + x * scale) * bits // 8:][:3] for i in range(width // 248)]
            return [i for i, color in enumerate(colors) if max(abs(a - b) for a, b in zip(color, colors[0])) > 20]
        first, later = marked(100), marked(150)
        self.assertTrue(first and later and max(first) < min(later), (first, later))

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

    def test_reads_a_script_from_a_pipe_of_the_shell(self):
        reading, writing = os.pipe()
        os.write(writing, b"return 'piped'")
        os.close(writing)
        self.addCleanup(os.close, reading)
        done = subprocess.run([SANDBOX, "eval", "FailTest", "-f", f"/dev/fd/{reading}"], pass_fds=[reading], capture_output=True, text=True, timeout=30)
        self.assertEqual((done.returncode, done.stdout), (0, "piped\n"), done.stderr)
        for path in ("/nowhere.js", "/"):
            with self.subTest(path):
                done = skyroom("eval", "FailTest", "-f", path)
                self.assertEqual((done.returncode, done.stderr), (1, f"skyroom: cannot read {path}\n"))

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


class TwoScripts(unittest.TestCase):
    def setUp(self):
        status, reply = launch(OVERLAYS)
        self.assertEqual(status, 0, reply)
        self.addCleanup(skyroom, "quit", "Overlays")

    def begin(self, script):
        other = subprocess.Popen([SANDBOX, "eval", "Overlays", "console.log('begun'); " + script], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(other.communicate)
        self.assertEqual(other.stdout.readline(), "begun\n")
        return other

    def test_a_finger_stays_down_when_another_script_is_stopped(self):
        other = self.begin("""const press = objc.send(objc.send('UILongPressGestureRecognizer', 'alloc'), 'init');
            objc.send(press, 'setMinimumPressDuration:', 0);
            objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'addGestureRecognizer:', press);
            const held = app.longPress(200, 300, { duration: 3000 });
            await sleep(2500);
            const state = objc.send(press, 'state');
            await held;
            return state""")
        self.assertEqual(skyroom("eval", "Overlays", "--timeout", "1", "await sleep(1e6)").returncode, 5)
        self.assertEqual(other.communicate(), ("1\n", ""))   # began

    def test_a_failure_tells_only_what_its_own_script_did(self):
        other = self.begin("for (let i = 0; i < 5; i++) { await app.tap(1, 1) } throw 'mine'")
        done = skyroom("eval", "Overlays", "--timeout", "1", "await app.tap(2, 2); await sleep(1e6)")
        self.assertRegex(done.stderr, r"Already sent to the app: app\.tap\(2, 2\)\n$")
        self.assertRegex(other.communicate()[1], r"the last 3 of 5: app\.tap\(1, 1\); app\.tap\(1, 1\); app\.tap\(1, 1\)\n$")

    def test_the_script_that_restarts_the_app_gets_the_answer(self):
        other = self.begin("while (!globalThis.another) { await sleep(50) } await app.set({ locale: 'cs_CZ' })")
        done = skyroom("eval", "Overlays", "globalThis.another = true; await sleep(10000)")
        self.assertEqual((done.returncode, done.stderr.splitlines()[0]), (6, "skyroom: Overlays went away before the script finished"))
        self.assertEqual((other.communicate(), other.returncode), (("", ""), 0))
