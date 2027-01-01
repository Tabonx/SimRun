"""Pictures of MacTest's windows (tests/apps/mactest/Screens.swift) by their content: `skyroom screenshot` and `app.screenshot`.

make core build/apps/MacTest.app && PROFILE=x python3 -m unittest discover -s tests/mac
"""
import collections
import json
import os
import plistlib
import re
import socket
import struct
import subprocess
import tempfile
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APP = ("MacTest", "-p", os.environ["PROFILE"])
SANDBOX = os.path.join(ROOT, "tools/sandbox")
BEHIND = (128, 128, 128)


def skyroom(*args):
    return subprocess.run([SANDBOX, *args], capture_output=True, text=True, timeout=60)


class Picture:
    def __init__(self, path):
        bmp = path + ".bmp"
        subprocess.run(["sips", "-s", "format", "bmp", path, "--out", bmp], check=True, capture_output=True)
        with open(bmp, "rb") as f:
            self.data = f.read()
        self.start, (self.width, height), bits = (struct.unpack_from("<I", self.data, 10)[0], struct.unpack_from("<ii", self.data, 18),
                                                  struct.unpack_from("<H", self.data, 28)[0])
        self.height, self.down, self.bytes = abs(height), height < 0, bits // 8
        self.row = (self.width * bits + 31) // 32 * 4

    def at(self, x, y):
        at = self.start + int(y if self.down else self.height - 1 - y) * self.row + int(x) * self.bytes
        blue, green, red = self.data[at:at + 3]
        return red, green, blue

    def colors(self, box, scale=1):
        """of a script's box"""
        x, y, width, height = (int(box[k] * scale) for k in ("x", "y", "width", "height"))
        return [self.at(i, j) for j in range(y, y + height) for i in range(x, x + width)]


def far(a, b):
    return max(abs(p - q) for p, q in zip(a, b))


def most(colors):
    return collections.Counter(colors).most_common(1)[0][0]


class WindowTest(unittest.TestCase):
    maxDiff = None
    options = ()

    @classmethod
    def setUpClass(cls):
        done = skyroom("run", "--detach", "--headless", "--mute", "-p", APP[2], *cls.options, os.path.join(ROOT, "build/apps/MacTest.app"))
        if done.returncode:
            raise RuntimeError(done.stdout + done.stderr)
        cls.pid = re.search(r"pid (\d+)", done.stdout)[1]
        cls.addClassCleanup(skyroom, "quit", *APP)
        folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(folder.cleanup)
        cls.path = os.path.join(folder.name, "picture.png")
        skyroom("eval", *APP, "objc.send('Probe', 'putAway::', 'MacTest', 'close')")

    def script(self, script):
        done = skyroom("eval", *APP, "--json", "const probe = (method, ...args) => objc.send('Probe', method, ...args); " + script)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return json.loads(done.stdout).get("value")

    def open(self, title, *calls):
        """the app with a window opened, which the test closes again"""
        self.script("".join(f"probe({call}); await app.waitForIdle({{ timeout: 10000 }}); " for call in calls))
        self.addCleanup(self.script, f"probe('putAway::', '{title}', 'close'); await app.waitForIdle({{ timeout: 10000 }})")

    def picture(self, *options, **places):
        """a picture, the size of its screen, and the box of each element"""
        skyroom("screenshot", *APP, self.path, *options)
        found = self.script("return [app.screen(), " + ", ".join(f"await app.{place}.first().boundingBox()" for place in places.values()) + "]")
        return Picture(self.path), found[0], dict(zip(places, found[1:]))


class PictureTest(WindowTest):
    def assertFails(self, why, *options):
        done = skyroom("screenshot", *APP, self.path, *options)
        self.assertEqual(done.returncode, 1, done.stdout)
        self.assertIn(why, done.stderr)

    def assertShows(self, picture, box, scale):
        """there are letters in the box, and none in a line above and below it"""
        inside = picture.colors(box, scale)
        around = most(inside)
        self.assertGreater(max(far(c, around) for c in inside), 80, "nothing is written there")
        for y in (box["y"] - 1, box["y"] + box["height"]):
            for color in picture.colors({**box, "y": y, "height": 1}, scale):
                self.assertLess(far(color, around), 40, "something is written beside it")

    def test_several_windows(self):
        self.open("Inbox", "'openWindow:', 'library'")
        self.open("AppKit", "'appKit'")
        self.script("""const windows = [...objc.send(objc.send('NSApplication', 'sharedApplication'), 'windows')];
            for (const [title, x, y] of [['Inbox', 100, 100], ['AppKit', 60, 320]]) {   // macOS opens one where it was last, maybe behind the other
              objc.send(windows.find(w => objc.send(w, 'isVisible') && objc.send(w, 'title') === title), 'setFrameOrigin:', { x, y });
            }
            await app.waitForIdle({ timeout: 10000 })""")
        picture, screen, box = self.picture(letter="getByTestId('size.Letter')", photo="getByTestId('size.Photo')", left="getByRole('radio', { name: 'Left' })")
        scale = screen["scale"]
        self.assertEqual((picture.width, picture.height), (screen["width"] * scale, screen["height"] * scale))
        self.assertShows(picture, box["letter"], scale)
        self.assertShows(picture, box["photo"], scale)
        self.assertShows(picture, box["left"], scale)
        corners = [picture.at(x, y) for x in (0, picture.width - 1) for y in (0, picture.height - 1)]
        self.assertIn(BEHIND, corners, "what no window covers")

    def test_a_part_and_a_scale(self):
        self.open("AppKit", "'appKit'")
        whole, screen, _ = self.picture()
        clip, scale = {"x": 10, "y": 20, "width": 200, "height": 100}, screen["scale"]
        part, _, _ = self.picture("--clip", ",".join(map(str, clip.values())))
        self.assertEqual((part.width, part.height), (200 * scale, 100 * scale))
        self.assertEqual(part.colors({**clip, "x": 0, "y": 0}, scale), whole.colors(clip, scale))
        small, _, _ = self.picture("--scale", "1")
        self.assertEqual((small.width, small.height), (screen["width"], screen["height"]))
        self.assertFails("nothing of the screen is in the clip", "--clip", "9000,0,10,10")

    def test_one_window_and_what_is_in_it(self):
        self.open("Inbox", "'openWindow:', 'library'")
        self.open("Controls", "'openWindow:', 'controls'")
        inbox = "app.getByRole('window', { name: 'Inbox' })"
        for of in (inbox, inbox + ".getByRole('row', { name: 'Letter' })", "app.getByRole('window').nth(1)"):
            with self.subTest(of):
                self.script("await app.getByRole('window', { name: 'Controls' }).tap()")   # in front of it
                box, scale = self.script(f"const of = {of}, {{ ref }} = await of.info(); await of.screenshot({{ path: '{self.path}' }}); return [await app.ref(ref).boundingBox(), app.screen().scale]")
                alone = Picture(self.path)
                self.assertEqual((alone.width, alone.height), (box["width"] * scale, box["height"] * scale))
                skyroom("screenshot", *APP, self.path, "--clip", ",".join(str(box[key]) for key in ("x", "y", "width", "height")))
                whole = {**box, "x": 0, "y": 0}
                self.assertLess(max(map(far, alone.colors(whole, scale), Picture(self.path).colors(whole, scale))), 10)   # glass isn't the same twice

    def test_over_a_window(self):
        self.open("Controls", "'openWindow:', 'controls'")
        for what, text in (("sheet", "Really?"), ("popover", "In the popover"), ("alert", "Delete the order?")):
            with self.subTest(what):
                self.script(f"probe('show::', '{what}', true); await app.waitForIdle({{ timeout: 10000 }})")
                picture, screen, box = self.picture(text=f"getByText({text!r})")
                self.assertShows(picture, box["text"], screen["scale"])
                self.script(f"probe('show::', '{what}', false); await app.waitForIdle({{ timeout: 10000 }})")

    def test_a_menu_at_the_edge_of_the_display(self):
        self.script("probe('menuBar:', true); await app.waitForIdle({ timeout: 10000 }); await app.getByRole('button', { name: 'Mail' }).tap()")
        self.addCleanup(self.script, "await app.press('Escape'); probe('menuBar:', false)")
        picture, screen, box = self.picture(item="getByRole('menuitem', { name: 'Check Now' })")
        inside = {**box["item"], "x": box["item"]["x"] + 10, "width": box["item"]["width"] - 20}
        self.assertShows(picture, inside, screen["scale"])

    def film(self, script):
        """the answer, the film's size and its stills, each a function of a point"""
        video, sheet = self.path + ".mp4", self.path + ".sheet.png"
        done = skyroom("eval", *APP, "--json", "--video", video, "--sheet", sheet, "const probe = (method, ...args) => objc.send('Probe', method, ...args); " + script)
        reply = json.loads(done.stdout)
        self.assertIn("value", reply, done.stderr)
        if "error" in reply["recording"]:
            return reply, None, []
        with open(video, "rb") as f:
            data = f.read()
        header = data.index(b"tkhd") - 4
        width, height = (size >> 16 for size in struct.unpack_from(">II", data, header + struct.unpack_from(">I", data, header)[0] - 8))
        stills, scale = Picture(sheet), 240 / width
        across, down = 248, round(height * scale) + 26
        places = [(8 + across * i, 26 + down * row) for row in range(stills.height // down) for i in range(stills.width // across)]
        places = [(x, y) for x, y in places if any(far(stills.at(x + dx, y + 20), stills.at(0, 0)) > 5 for dx in range(0, 240, 20))]   # the rest is empty
        return reply, (width, height), [lambda x, y, at=at: stills.at(at[0] + x * scale, at[1] + y * scale) for at in places]

    def test_a_film_of_windows_that_need_more_and_more_room(self):
        self.open("Controls", "'openWindow:', 'controls'")
        self.addCleanup(self.script, "probe('menuBar:', false)")
        reply, size, stills = self.film("""
            probe('menuBar:', true); await app.waitForIdle(); await sleep(300);
            await app.getByRole('button', { name: 'Mail' }).tap(); await app.waitForIdle(); await sleep(300);
            const open = [app.screen(), await app.getByRole('menuitem', { name: 'Check Now' }).boundingBox()];
            await app.press('Escape'); await app.waitForIdle(); await sleep(500); return open""")
        screen, item = reply["value"]
        scale = screen["scale"]
        self.assertEqual(size, (screen["width"] * scale, screen["height"] * scale))
        beside = ((item["x"] + item["width"] - 8) * scale, (item["y"] + 2) * scale)
        shown = [far(still(*beside), BEHIND) > 20 for still in stills]
        self.assertEqual((shown[0], any(shown), shown[-1]), (False, True, False), "the menu opens and closes")

    def test_only_a_film_has_the_pointer(self):
        self.open("AppKit", "'appKit'")
        reply, size, stills = self.film(f"""
            const {{ width, height }} = app.screen(); await app.mouse.move(width - 30, height / 2); await app.waitForIdle();
            for (let i = 7; i >= 0; i--) {{ await app.mouse.move(width / 2 - 20 * i, height - 12); await sleep(50) }}
            await app.waitForIdle(); await app.screenshot({{ path: '{self.path}' }}); return app.screen().scale""")
        y, scale = size[1] - 12 * reply["value"], reply["value"]
        picture = Picture(self.path)

        def differs(still, moves_left=0):
            x = size[0] / 2 - 20 * moves_left * scale
            return max(far(still(x + dx * scale, y + dy * scale), picture.at(x + dx * scale, y + dy * scale)) for dx in range(0, 9, 2) for dy in range(2, 11, 2))
        self.assertLess(differs(stills[0]), 40)
        self.assertEqual([i for i in range(8) if not any(differs(still, i) > 80 for still in stills)], [], "where no still has the arrow")
        self.assertGreater(differs(stills[-1]), 80, "the arrow")

    def test_windows_outside_of_the_display(self):
        self.open("AppKit", "'appKit'")
        before = self.script("return app.screen()")
        move = """const window = objc.send(objc.send('NSApplication', 'sharedApplication'), 'keyWindow'), { x, y } = objc.send(window, 'frame');
            const to = async end => { for (let i = 1; i <= 30; i++) { objc.send(window, 'setFrameOrigin:', { x: x + i * (end - x) / 30, y }); await sleep(20) } };"""
        with self.subTest("over the edge"):
            reply, size, stills = self.film(move + "await to(-300); await sleep(700); return app.screen()")
            self.assertEqual(reply["value"], before)
            self.assertEqual(reply["warnings"], [])
            width = before["width"] * before["scale"]
            self.assertEqual([far(stills[-1](x, size[1] / 2), BEHIND) > 20 for x in (20, width - 20, width + 20)], [True, True, False], "all of the window where it is last")
            picture, screen, box = self.picture(left="getByRole('radio', { name: 'Left' })")
            self.assertEqual((picture.width, picture.height), (screen["width"] * screen["scale"], screen["height"] * screen["scale"]))
            self.assertLess(box["left"]["x"] + box["left"]["width"], 300, "it is over the edge")
            self.assertShows(picture, box["left"], screen["scale"])
        with self.subTest("one of two nowhere on it"):
            self.script("probe('openWindow:', 'library'); await app.waitForIdle({ timeout: 10000 })")
            reply, size, _ = self.film(move + "objc.send(window, 'setStyleMask:', 0); await to(-3000); await sleep(1000); return (await app.getByRole('window').all()).length")
            self.assertEqual((reply["value"], reply["warnings"]), (2, []))
            self.assertLess(size[0], 3000 * before["scale"])
            self.script("probe('putAway::', 'Inbox', 'close'); await app.waitForIdle({ timeout: 10000 })")
        with self.subTest("nowhere on it"):
            reply, _, _ = self.film(move + "objc.send(window, 'setStyleMask:', 0); await to(-3000); await sleep(1000); return app.snapshot()")
            self.assertIn('window "AppKit"', reply["value"])
            self.assertIn("on a display", reply["warnings"][0])
            if skyroom("screenshot", *APP, self.path).returncode:   # not every Mac draws it
                self.assertFails("none is on a display")
            else:
                picture, screen, box = self.picture(left="getByRole('radio', { name: 'Left' })")
                self.assertEqual((picture.width, picture.height), (screen["width"] * screen["scale"], screen["height"] * screen["scale"]))
                self.assertShows(picture, box["left"], screen["scale"])

    def test_a_film_that_needs_more_room_than_the_encoder_has(self):
        self.open("AppKit", "'appKit'")
        reply, size, stills = self.film("""
            const window = objc.send(objc.send('NSApplication', 'sharedApplication'), 'keyWindow'), screen = objc.send(objc.send(window, 'screen'), 'frame'), { scale } = app.screen();
            const to = async (x, y, width, height) => {
                objc.send(window, 'setFrame:display:', { x: x / scale, y: y / scale, width: width / scale, height: height / scale }, true); await app.waitForIdle(); await sleep(300) };
            objc.send(window, 'setStyleMask:', 0); await to(0, 0, 5120, 2880); await to(-4600, -2600, 5120, 2880); await to(100, 300, 1200, 800);
            objc.send(window, 'setFrameOrigin:', { x: -5000, y: 0 }); await sleep(1000);
            await to(screen.width * scale - 700, screen.height * scale - 800, 600, 400); objc.send(window, 'setAlphaValue:', 0); await sleep(300)""")
        self.assertNotIn("error", reply["recording"])
        self.assertRegex(reply["warnings"][0], r"^No window of the app was on a display, for about .* s of the film\. The windows of the app took more room than a film can have")
        self.assertLess(size[0] * size[1], 36e6)
        self.assertTrue(any(far(still(x, y), BEHIND) > 20 for still in stills[-2:] for x in range(0, size[0], 100) for y in range(0, size[1], 100)),
                        "the window that was back on the display before the last one went")

    def test_a_film_while_no_window_is_open(self):
        with self.subTest("the last one closes"):
            reply, _, stills = self.film("probe('appKit'); await app.waitForIdle(); await sleep(300); probe('putAway::', 'AppKit', 'close'); await sleep(300)")
            self.assertGreaterEqual(reply["recording"]["frames"], 2)
        with self.subTest("none at all"):
            reply, _, _ = self.film("await sleep(100)")
            self.assertEqual(reply["recording"], {"error": "The app has drawn nothing"})

    def test_settings_in_light_and_dark(self):
        self.addCleanup(self.script, "probe('appearance:', 'light')")
        self.open("General", "'openSettings'")
        for look, low, high in (("light", 200, 255), ("dark", 0, 90)):
            with self.subTest(look):
                self.script(f"probe('appearance:', '{look}'); await app.waitForIdle({{ timeout: 10000 }})")
                picture, screen, box = self.picture(flag="getByRole('checkbox', { name: 'Flag' })", tab="getByRole('tab', { name: 'Advanced' })")
                flag, tab = (picture.colors(box[name], screen["scale"]) for name in ("flag", "tab"))
                around = most(flag)
                self.assertTrue(all(low <= c <= high for c in around), around)
                self.assertGreater(max(far(c, around) for c in flag), 80, "the checkbox")
                around = most(tab)
                self.assertGreater(max(far(c, around) for c in tab), 80, "the tab")

    def test_glass(self):
        """Liquid Glass shows the stripes that are behind it, blurred: a picture that isn't the window server's has them sharp or none."""
        self.open("Glass", "'openWindow:', 'glass'")
        picture, screen, _ = self.picture()
        scale = screen["scale"]
        top = screen["height"] - 200   # below the title bar, in stripes of 25

        def stripes(y):   # how red each one between the edges of the glass is
            reds = [picture.at((25 * i + 12) * scale, (top + y) * scale) for i in range(5, 11)]
            return [red - blue for red, _, blue in reds]

        def contrast(values):
            return sum(values[::2]) / 3 - sum(values[1::2]) / 3
        outside, inside = abs(contrast(stripes(20))), abs(contrast(stripes(65)))
        self.assertGreater(outside, 300)
        self.assertGreater(inside, 5, "the glass doesn't show what is behind it")
        self.assertLess(inside, outside * 0.8, "there is no glass")

    def preview(self, height=640, **fields):
        """as SkyRoom's own window asks for it"""
        sandbox = subprocess.run([os.path.join(ROOT, "tools/sandbox"), "env"], capture_output=True, text=True).stdout
        with socket.socket(socket.AF_UNIX) as server:
            server.connect(sandbox.split("SKYROOMD_SOCKET=")[1].split()[0])
            request = plistlib.dumps({"action": "preview", "instance": self.pid, "height": height, **fields}, fmt=plistlib.FMT_BINARY)
            server.sendall(struct.pack("=I", len(request)) + request)
            return plistlib.loads(server.recv(struct.unpack("=I", server.recv(4, socket.MSG_WAITALL))[0], socket.MSG_WAITALL))

    def test_a_preview(self):
        self.assertEqual(self.preview(), {})
        self.open("AppKit", "'appKit'")
        whole, _, _ = self.picture()
        reply = self.preview(200)
        with open(self.path + ".jpeg", "wb") as f:
            f.write(reply["jpeg"])
        small = Picture(self.path + ".jpeg")
        self.assertEqual((small.width, small.height), (round(whole.width * 200 / whole.height), 200))
        self.assertLess(far(small.at(small.width / 2, 100), whole.at(whole.width / 2, whole.height / 2)), 20)
        self.assertEqual(self.preview(200, since=reply["drawn"]), {"unchanged": True})
        self.open("Inbox", "'openWindow:', 'library'")
        self.assertIn("jpeg", self.preview(200, since=reply["drawn"]))

    def test_a_web_page_that_stays_open(self):
        opened, page, closed = self.script("""
            const make = (name, ...init) => objc.send(objc.send(name, 'alloc'), ...init), nsapp = objc.send('NSApplication', 'sharedApplication');
            const window = make('NSWindow', 'initWithContentRect:styleMask:backing:defer:', { x: 100, y: 100, width: 300, height: 200 }, 1, 2, false);
            objc.send(window, 'setReleasedWhenClosed:', false);
            const view = make('WKWebView', 'initWithFrame:configuration:', { x: 0, y: 0, width: 300, height: 200 }, make('WKWebViewConfiguration', 'init'));
            objc.send(window, 'setTitle:', 'Page');
            objc.send(window, 'setContentView:', view);
            const seen = () => [window, nsapp].map(o => Boolean(objc.send(o, 'occlusionState') & 2));
            const open = async () => { objc.send(window, 'makeKeyAndOrderFront:', null); await app.waitForIdle(); return seen(); };
            await open(); objc.send(window, 'orderOut:', null); await app.waitForIdle(); const closed = seen()[0], opened = await open();
            objc.send(view, 'loadHTMLString:baseURL:', `<body style="background: rgb(0, 160, 0)"><script>
              frames = 0; (function next() { frames++; requestAnimationFrame(next); })()</script>`, null);
            await sleep(5000);
            return [opened, await web.evaluate('[document.visibilityState, frames > 60]'), closed]""")
        self.addCleanup(self.script, "probe('putAway::', 'Page', 'close'); await app.waitForIdle({ timeout: 10000 })")
        self.assertEqual((opened, page, closed), ([True, True], ["visible", True], False))
        picture, _, _ = self.picture()
        with open(self.path + ".jpeg", "wb") as f:
            f.write(self.preview(200)["jpeg"])
        preview = Picture(self.path + ".jpeg")
        _, (width, height), stills = self.film("await sleep(500)")
        green = (0, 160, 0)
        for name, color in (("picture", picture.at(picture.width / 2, picture.height / 2)), ("preview", preview.at(preview.width / 2, 100)),
                            ("film", stills[-1](width / 2, height / 2))):
            self.assertLess(far(color, green), 60, name)

    def test_nothing_to_see(self):
        with self.subTest("hidden"):
            self.script("probe('appKit'); probe('putAway::', '', 'hide')")
            self.assertFails("the app is hidden")
            self.script("probe('putAway::', '', 'unhide'); probe('putAway::', 'AppKit', 'close'); await app.waitForIdle()")
        with self.subTest("closed"):
            self.assertFails("no window is open")
            self.assertIn("no window is open", self.script(f"return await app.screenshot({{ path: '{self.path}' }}).catch(String)"))

    def test_zz_while_the_main_thread_hangs(self):
        self.script("probe('appKit'); await app.waitForIdle({ timeout: 10000 })")
        before, _, _ = self.picture()
        self.script("probe('hang')")
        time.sleep(0.5)
        done = skyroom("screenshot", *APP, self.path)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertIn("hadn't come to rest", done.stdout + done.stderr)
        hung = Picture(self.path)
        self.assertEqual((hung.width, hung.height), (before.width, before.height))
        self.assertGreater(far(hung.at(hung.width // 2, 20), BEHIND), 40)
