"""`skyroom inspect` of MacTest's windows beside their picture: where the layers are, and the colors, the contrast and the font of their texts."""
import json
import os
import subprocess
import threading

import test_picture
from test_picture import APP, far, most, skyroom

RED, WHITE, BLUE = (204, 0, 0), (255, 255, 255), (0, 0, 153)   # of ColorsView (Screens.swift)


def rgb(color):
    return tuple(int(color[i:i + 2], 16) for i in (1, 3, 5))


def luminance(color):
    return sum(w * (c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4) for w, c in zip((0.2126, 0.7152, 0.0722), (c / 255 for c in color)))


class InspectTest(test_picture.WindowTest):
    def inspect(self, *options, status=0):
        done = skyroom("inspect", *APP, *options)
        self.assertEqual(done.returncode, status, done.stdout + done.stderr)
        return done.stdout + done.stderr

    def at(self, box, across=0.5):
        """the layers and the elements in the middle of a box"""
        return json.loads(self.inspect("--json", "--at", f"{box['x'] + box['width'] * across},{box['y'] + box['height'] / 2}"))

    def test_colors_and_fonts_of_texts(self):
        self.open("Colors", "'openWindow:', 'colors'")
        names = ("Plain", "Faded", "Rounded", "Two colors", "Less opaque", "Striped", "Covered")
        picture, screen, boxes = self.picture(Pay="getByRole('button', { name: 'Pay' })", Badge="getByRole('image', { name: 'Badge' })", **{name.split()[0]: f"getByText('{name}')" for name in names})
        scale = picture.width / screen["width"]
        for name, color, background, font in (("Plain", RED, WHITE, "System Font Bold 19"), ("Faded", None, WHITE, "System Font Regular 15"),
                                              ("Rounded", RED, WHITE, ".SF NS Rounded Regular 15"), ("Pay", WHITE, BLUE, "unknown")):
            with self.subTest(name):
                found = self.at(boxes[name])
                layer, element = found["layers"][0], found["elements"][0]
                seen = {key: rgb(layer["seen"][key]) for key in ("color", "background")}
                pixels = picture.colors(layer["screen"], scale)
                self.assertEqual(seen["background"], most(pixels))
                farthest = max(far(p, seen["background"]) for p in pixels)
                self.assertEqual(seen["color"], most([p for p in pixels if far(p, seen["background"]) > farthest - 3]))
                self.assertLessEqual(max(far(seen["color"], color or seen["color"]), far(seen["background"], background)), 12, seen)   # the profile of the display changes them a little
                a, b = sorted(luminance(c) for c in seen.values())
                self.assertAlmostEqual(layer["seen"]["contrast"], (b + 0.05) / (a + 0.05), delta=0.11)
                self.assertEqual((element["name"], element["font"]), (name, font))
                self.assertLess(max(abs(layer["screen"][k] - boxes[name][k]) for k in ("x", "y", "width", "height")), 1)
        for name, why in (("Two", "it has several colors"), ("Less", "it has several colors"), ("Badge", "it has several colors"), ("Striped", "what is behind it has several colors"), ("Covered", "it isn't seen")):
            with self.subTest(name):
                text = next(layer for layer in self.at(boxes[name])["layers"] if "seen" in layer)
                self.assertIn(why, text["seen"]["unknown"])
        self.assertRegex(self.inspect("--at", f"{boxes['Plain']['x'] + 20},{boxes['Plain']['y'] + 12}"), r"seen=#\w+ on #FFFFFF contrast=5\.\d\n(.*\n)*- text “Plain”.*, font System Font Bold 19\n")

    def test_layers_on_glass_and_in_several_windows(self):
        self.open("AppKit", "'appKit'")
        self.open("Inbox", "'openWindow:', 'library'")
        picture, screen, boxes = self.picture(window="getByRole('window', { name: 'Inbox' })", row="getByRole('row', { name: 'Inbox, 3' })",
                                              heading="getByRole('heading', { name: 'Mail' })", tab="getByRole('radio', { name: 'Grid' })")
        tree = json.loads(self.inspect("--json"))["layers"]
        self.assertEqual(tree[0]["bounds"], [0, 0, screen["width"], screen["height"]])
        window = self.at(boxes["window"])["layers"]
        self.assertEqual([layer["screen"] for layer in window if layer.get("name") == "Inbox"], [boxes["window"]])
        for name, across in (("row", 0.4), ("heading", 0.5), ("tab", 0.5)):   # glass is above them in the tree
            with self.subTest(name):
                front = next(layer for layer in self.at(boxes[name], across)["layers"] if layer.get("compositingFilter") != "destOut")
                self.assertEqual(rgb(front["seen"]["background"]), most(picture.colors(front["screen"], picture.width / screen["width"])))
        self.assertIn("matches", self.inspect("--check"))

    def test_changes_a_layer(self):
        self.open("AppKit", "'appKit'")
        where = "app.getByText('In First').boundingBox()"
        before = self.script(f"return await {where}")
        label = next(layer for layer in self.at(before)["layers"] if layer.get("view") == "NSTextField")
        self.inspect("--set", str(label["id"]), f"position=[{label['position'][0] + 10},{label['position'][1]}]")
        self.assertEqual(self.script(f"return await {where}")["x"], before["x"] + 10)
        self.inspect("--set", str(label["id"]), "hidden=true")
        self.assertEqual(self.script("return app.getByText('In First').count()"), 0)
        self.assertIn("There is no layer 999999", self.inspect("--set", "999999", "hidden=true", status=1))
        self.assertIn("can't be set", self.inspect("--set", str(label["id"]), "font=1", status=1))
        window = next(layer for layer in self.at(before)["layers"] if layer.get("name") == "AppKit")
        self.assertIn("it is the whole window", self.inspect("--set", str(window["id"]), "position=[100,100]", status=1))

    def test_font_of_a_button_with_its_own(self):
        self.open("AppKit", "'appKit'")
        self.script("""const find = view => objc.send(view, 'isKindOfClass:', objc.send('NSButton', 'class')) && objc.send(view, 'title') === 'Loud' ? view
              : [...objc.send(view, 'subviews')].map(find).find(Boolean);
            const windows = [...objc.send(objc.send('NSApplication', 'sharedApplication'), 'windows')].filter(w => objc.send(w, 'title') === 'AppKit' && objc.send(w, 'isVisible'));
            const font = objc.send('NSFont', 'boldSystemFontOfSize:', 24);
            objc.send(find(objc.send(windows[0], 'contentView')), 'setAttributedTitle:',
              objc.send(objc.send('NSAttributedString', 'alloc'), 'initWithString:attributes:', 'Loud', { NSFont: font }));
            await app.waitForIdle()""")
        elements = self.at(self.script("return await app.getByRole('checkbox', { name: 'Loud' }).boundingBox()"))["elements"]
        self.assertEqual(elements[0]["font"], "System Font Bold 24")

    def test_an_alert_that_blocks_the_main_queue(self):
        self.script("await app.getByRole('menuitem', { name: 'Ask' }).tap(); await app.getByRole('button', { name: 'Yes' }).waitFor()")
        self.addCleanup(self.script, "await app.getByRole('button', { name: 'Yes' }).tap()")
        self.assertIn("NSAlertContentView", self.inspect())

    def test_watches_a_window_that_moves(self):
        self.open("AppKit", "'appKit'")
        self.open("Inbox", "'openWindow:', 'library'")
        watch = subprocess.Popen([os.path.join(test_picture.ROOT, "tools/sandbox"), "inspect", *APP, "--json", "--watch"], stdout=subprocess.PIPE, text=True)
        self.addCleanup(watch.communicate)
        self.addCleanup(watch.terminate)
        timer = threading.Timer(20, watch.kill)
        self.addCleanup(timer.cancel)
        timer.start()
        self.assertIn("layers", json.loads(watch.stdout.readline()))
        self.script("""const windows = [...objc.send(objc.send('NSApplication', 'sharedApplication'), 'windows')].filter(w => objc.send(w, 'isVisible'));
            const { x, y } = objc.send(windows.find(w => objc.send(w, 'title') === 'Inbox'), 'frame'), left = Math.min(...windows.map(w => objc.send(w, 'frame').x));
            objc.send(windows.find(w => objc.send(w, 'title') === 'Inbox'), 'setFrameOrigin:', { x: left - 50, y })""")
        label = self.script("return await app.getByText('In First').boundingBox()")   # its window has another place from the leftmost one
        layer = next(layer for layer in self.at(label)["layers"] if layer.get("view") == "NSTextField")
        self.assertAlmostEqual(layer["screen"]["x"], label["x"], delta=5)
        self.assertTrue(any("position" in line for line in watch.stdout), "nothing of the move before the time was up")
