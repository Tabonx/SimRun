"""Pictures of MacTest's windows (tests/apps/mactest/Screens.swift) by their content: `skyroom screenshot` and `app.screenshot`.

make core build/apps/MacTest.app && PROFILE=x python3 -m unittest discover -s tests/mac
"""
import collections
import json
import os
import struct
import subprocess
import tempfile
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APP = ("MacTest", "-p", os.environ["PROFILE"])
BEHIND = (128, 128, 128)


def skyroom(*args):
    return subprocess.run([os.path.join(ROOT, "tools/sandbox"), *args], capture_output=True, text=True, timeout=60)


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

    @classmethod
    def setUpClass(cls):
        done = skyroom("run", "--detach", "--headless", "--mute", "-p", APP[2], os.path.join(ROOT, "build/apps/MacTest.app"))
        if done.returncode:
            raise RuntimeError(done.stdout + done.stderr)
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
