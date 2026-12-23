"""simrun widgets: SystemTest's widget extension, SystemWidgets, drawn into images (docs/system.md)."""
import os
import struct
import subprocess
import tempfile
import unittest

from simrun import simrun_json
from system import AppTest


def pixel(path, x, y):
    """the image's size, and the color at a fraction of it"""
    with tempfile.TemporaryDirectory() as tmp:
        bmp = os.path.join(tmp, "image.bmp")
        subprocess.run(["sips", "-s", "format", "bmp", path, "--out", bmp], check=True, capture_output=True)
        with open(bmp, "rb") as f:
            data = f.read()
    start, (width, height), bits = struct.unpack_from("<I", data, 10)[0], struct.unpack_from("<ii", data, 18), struct.unpack_from("<H", data, 28)[0]
    row = int(abs(height) * y) if height < 0 else int(height * (1 - y))
    at = start + row * ((width * bits + 31) // 32 * 4) + int(width * x) * bits // 8
    blue, green, red = data[at:at + 3]
    return (width, abs(height)), (red, green, blue)


class Widgets(AppTest):
    def setUp(self):
        self.launch("-d", "iPhone 18 Pro")
        self.images = tempfile.TemporaryDirectory()
        self.addCleanup(self.images.cleanup)

    def draw(self, *options, status=0):
        got, value = simrun_json("widgets", self.app, "-o", self.images.name, *options)
        self.assertEqual(got, status, value)
        return value

    def test_list(self):
        _, value = simrun_json("widgets", self.app)
        colors, broken = value["widgets"]
        self.assertEqual((colors["kind"], colors["name"], colors["description"]), ("colors", "Colors", "Red, then blue"))
        self.assertEqual((colors["families"], broken["families"]), (["small", "medium", "circular"], ["large"]))

    def test_timeline(self):
        timeline, = self.draw("--kind", "colors", "--family", "small")["widgets"][0]["timelines"]
        self.assertEqual([entry["date"] for entry in timeline["entries"]], ["2001-01-01T00:00:00Z", "2001-01-01T01:00:00Z"])
        (size, (red, _, blue)), (_, (red_later, _, blue_later)) = (pixel(entry["path"], 0.2, 0.2) for entry in timeline["entries"])
        self.assertEqual(size, (474, 474))
        self.assertTrue(red > 200 > 100 > blue and blue_later > 200 > 100 > red_later, (red, blue, red_later, blue_later))

    def test_dark_and_limit(self):
        timelines = self.draw("--kind", "colors", "--dark", "--limit", "1")["widgets"][0]["timelines"]
        self.assertEqual([(t["family"], t["count"], len(t["entries"])) for t in timelines], [("small", 2, 1), ("medium", 2, 1), ("circular", 2, 1)])
        _, (red, green, blue) = pixel(timelines[1]["entries"][0]["path"], 0.2, 0.2)
        self.assertTrue(green > 150 and red < 100, (red, green, blue))

    def test_mistakes(self):
        for options, message in ((("--kind", "none"), "no widget none"), (("--family", "huge"), "no family huge"),
                                 (("--kind", "colors", "--family", "large"), "No widget comes in the family large"),
                                 (("--limit", "0"), "above 0")):
            self.assertIn(message, self.do("widgets", "-o", self.images.name, *options, status=1))
        self.assertIn("-o", self.do("widgets", "--dark", status=1))

    def test_extension_crashes(self):
        self.assertIn("exited (Trace/BPT trap", self.do("widgets", "-o", self.images.name, "--kind", "broken", status=1))
        self.assertEqual(self.draw("--kind", "colors", "--limit", "1")["widgets"][0]["kind"], "colors")


class WithoutWidgets(AppTest):
    app = "SystemUIKit"

    def test_says_so(self):
        self.launch()
        self.assertIn("no widget extension", self.do("widgets", status=1))


if __name__ == "__main__":
    unittest.main()
