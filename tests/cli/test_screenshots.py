"""`skyroom screenshot` and `skyroom diff` (docs/reference.md)."""
import os
import random
import shutil
import struct
import subprocess
import tempfile
import unittest
import zlib

from skyroom import OVERLAYS, SUI, skyroom, skyroom_json


def picture(path, *marks, width=1206, height=2622, noise=0):
    """A light gray one at 3x with marks on it: x, y, width, height in points and a gray."""
    rows = [bytearray(b"\xf0" * width * 3) for _ in range(height)]
    for x, y, w, h, gray in marks:
        for row in rows[round(y * 3):round((y + h) * 3)]:
            row[round(x * 3) * 3:round((x + w) * 3) * 3] = bytes([gray]) * (round((x + w) * 3) - round(x * 3)) * 3
    dice = random.Random(1)
    for _ in range(noise):   # single points, a little darker
        x, y = dice.randrange(134), dice.randrange(30, 280)
        for row in rows[y * 9:y * 9 + 3]:
            row[x * 27:x * 27 + 9] = b"\xd0" * 9
    chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    with open(path, "wb") as file:
        file.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) + chunk(b"sRGB", b"\0") +
                   chunk(b"IDAT", zlib.compress(b"".join(b"\0" + row for row in rows), 1)) + chunk(b"IEND", b""))
    return path


def chunks(png):
    """A PNG file's, checked: the kind and the data of each."""
    at = 8
    while at < len(png):
        length, kind = struct.unpack_from(">I4s", png, at)
        data = png[at + 8:at + 8 + length]
        if struct.unpack_from(">I", png, at + 8 + length)[0] != zlib.crc32(kind + data):
            raise ValueError(f"the checksum of {kind}")
        yield kind, data
        at += 12 + length


class Pictures(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp(prefix="skyroom-diff-", dir="/tmp")
        self.addCleanup(shutil.rmtree, self.folder)

    def path(self, name):
        return os.path.join(self.folder, name)


class Diff(Pictures):
    def diff(self, *marks, before=(), options=(), **more):
        status, reply = skyroom_json("diff", *options, picture(self.path("a.png"), *before), picture(self.path("b.png"), *marks, **more))
        self.assertEqual(status, int(reply["changed"]), reply)
        return tuple([tuple(round(r[side]) for side in ("x", "y", "width", "height")) for r in reply[kind]] for kind in ("regions", "carets"))

    def test_says_where_the_largest_first(self):
        self.assertEqual(self.diff((50, 100, 6, 6, 0), (200, 400, 100, 44, 0)), ([(200, 400, 100, 44), (50, 100, 6, 6)], []))

    def test_what_is_faint_counts_in_a_line_or_a_block(self):
        self.assertEqual(self.diff((50, 100, 39, 1, 0xD8), (50, 300, 4, 4, 0xD8)), ([], []))
        self.assertEqual(self.diff((50, 100, 40, 1, 0xD8), (50, 200, 1, 40, 0xD8), (50, 300, 5, 5, 0xD8))[0],
                         [(50, 100, 40, 1), (50, 200, 1, 40), (50, 300, 5, 5)])

    def test_noise_does_not_count(self):
        self.assertEqual(self.diff(noise=4000), ([], []))

    def test_what_moves_by_itself_does_not_count(self):
        marks = (30, 20, 60, 20, 0), (130, 861, 140, 5, 0), (100, 200, 2, 22, 0)   # the clock, the home indicator, a caret
        self.assertEqual(self.diff(*marks), ([], [(100, 200, 2, 22)]))
        self.assertEqual(len(self.diff(*marks, options=["--exact"])[0]), 3)

    def test_only_the_status_bar_is_left_out_at_the_top(self):
        for width, height, top in ((375, 667, 20), (874, 402, 0), (402, 874, 62)):   # with a home button, on its side, upright
            bar = {"width": width * 3, "height": height * 3}
            before = picture(self.path("a.png"), **bar)
            after = picture(self.path("b.png"), (0, 0, width, top + 12, 0), **bar)
            _, reply = skyroom_json("diff", before, after)
            self.assertEqual([(r["y"], r["height"]) for r in reply["regions"]], [(top, 12)], (width, height))

    def test_ignores_what_it_is_told_to(self):
        button = (200, 400, 100, 44, 0)
        self.assertEqual(self.diff(button, options=["--ignore", "200,400,100,44"]), ([], []))
        self.assertEqual(self.diff(button, options=["--ignore", "200,400,100,43", "--exact"])[0], [(200, 443, 100, 1)])
        self.assertEqual(skyroom("diff", "--ignore", "1,2", self.path("a.png"), self.path("b.png")).returncode, 2)

    def test_marks_the_changes(self):
        marked = self.path("marked.png")
        self.diff((0, 200, 402, 100, 0), options=["-o", marked])
        with open(marked, "rb") as file:
            self.assertEqual(struct.unpack(">II", file.read(24)[16:]), (402, 874))

    def test_what_cannot_be_compared(self):
        a, other = picture(self.path("a.png")), picture(self.path("b.png"), width=1320, height=2868)
        self.assertIn("different screens", skyroom("diff", a, other).stderr)
        for wrong in (other, "/nonexistent.png", __file__):
            self.assertEqual(skyroom("diff", a, wrong).returncode, 2)


class Sheet(Pictures):
    def sheet(self, *arguments):
        """The size of each sheet."""
        status, reply = skyroom_json("sheet", "-o", self.path("sheet.png"), *arguments)
        self.assertEqual(status, 0, reply)
        for sheet in reply["sheets"]:
            with open(sheet, "rb") as file:
                yield struct.unpack(">II", file.read(24)[16:])

    def test_puts_pictures_side_by_side(self):
        a, b = picture(self.path("a.png"), width=600, height=1240), picture(self.path("b.png"), width=150, height=90)
        self.assertEqual(list(self.sheet(a, "small=" + b)), [(20 + 300 + 20 + 150 + 20, 20 + 26 + 620 + 20)])
        self.assertEqual(list(self.sheet("--height", "180", b)), [(20 + 300 + 20, 20 + 26 + 180 + 20)])
        self.assertEqual(list(self.sheet("--clip", "100,50,900,20", a, b)), [(20 + 500 + 20 + 50 + 20, 20 + 26 + 20 + 20)])

    def test_starts_another_when_one_is_full(self):
        a = picture(self.path("a.png"), width=900, height=620)
        picture(self.path("sheet.png"), width=10, height=10)
        self.assertEqual(len(list(self.sheet(*[a] * 7))), 2)
        self.assertFalse(os.path.exists(self.path("sheet.png")))

    def test_what_it_cannot_do(self):
        a = picture(self.path("a.png"), width=60, height=60)
        for wrong in (["-o", "x.png"], ["-o", "x.jpg", a], [a], ["-o", "x.png", a, "/nonexistent.png"], ["-o", "x.png", __file__],
                      ["-o", "x.png", "--clip", "70,0,10,10", a], ["-o", "x.png", "--clip", "1,2", a], ["-o", "x.png", "--height", "0", a]):
            with self.subTest(wrong):
                self.assertEqual(skyroom("sheet", *wrong).returncode, 2)


class Screenshot(Pictures):
    def test_an_element_that_the_edge_of_the_screen_cuts(self):
        self.addCleanup(skyroom, "quit", "Overlays")
        skyroom("run", "--detach", "--headless", "--mute", OVERLAYS)
        shot = self.path("shot.png")
        _, taken = skyroom_json("eval", "Overlays", f"""const cut = app.getByRole("button", {{ name: "Taps" }}), {{ frame, visibleFrame }} = await cut.info();
                                                     await cut.screenshot({{ path: "{shot}", scale: 1 }}); return [frame.height, visibleFrame.height]""")
        whole, seen = taken["value"]
        self.assertLess(seen, whole)
        with open(shot, "rb") as file:
            self.assertEqual(struct.unpack(">II", file.read(24)[16:])[1], whole)

    def test_any_reader_sees_the_same(self):
        self.addCleanup(skyroom, "quit", "SUI")
        skyroom("run", "--detach", "--headless", "--mute", SUI)
        shot, small, again, cut = (self.path(name) for name in ("shot.png", "small.png", "again.png", "cut.png"))
        red = """const w = objc.send(objc.send("UIApplication", "sharedApplication"), "keyWindow");
                 const v = objc.send(objc.send("UIView", "alloc"), "init"), color = objc.send("UIColor", "colorWithRed:green:blue:alpha:", 1, 0.2, 0, 1);
                 objc.send(v, "setBackgroundColor:", color); objc.send(v, "setFrame:", { x: 0, y: 0, width: 402, height: 874 });
                 objc.send(w, "addSubview:", v); await app.waitForIdle()"""
        self.assertEqual(skyroom("screenshot", "SUI", "-o", shot).returncode, 0)
        subprocess.run(["sips", "-s", "format", "png", shot, "--out", again], check=True, capture_output=True)
        same = skyroom("diff", "--exact", shot, again)
        self.assertEqual((same.returncode, same.stdout), (0, "same\n"), same.stderr)
        skyroom("screenshot", "SUI", "--scale", "1", "-o", small)
        self.assertEqual(skyroom("diff", shot, small).stdout, "same\n")
        for area, status in (("10,20,30,40", 0), ("5000,0,30,30", 1), ("1,2", 2)):
            clipped = skyroom("screenshot", "SUI", "--scale", "1", "--clip", area, "-o", cut)
            self.assertEqual(clipped.returncode, status, clipped.stderr)
        with open(cut, "rb") as file:
            self.assertEqual(struct.unpack(">II", file.read(24)[16:]), (30, 40))

        painted = skyroom("eval", "SUI", red)
        self.assertEqual(painted.returncode, 0, painted.stderr)
        skyroom("screenshot", "SUI", "--scale", "1", "-o", small)
        bmp = self.path("small.bmp")
        subprocess.run(["sips", "-s", "format", "bmp", small, "--out", bmp], check=True, capture_output=True)
        with open(bmp, "rb") as file:
            data = file.read()
        offset, step = struct.unpack_from("<I", data, 10)[0], struct.unpack_from("<H", data, 28)[0] // 8
        middle = offset + 437 * ((402 * step + 3) // 4 * 4) + 201 * step
        self.assertEqual(tuple(data[middle:middle + 3]), (0, 51, 255))

        with open(shot, "rb") as file:
            whole = file.read()
        pixels = zlib.decompress(b"".join(data for kind, data in chunks(whole) if kind == b"IDAT"))
        self.assertEqual(len(pixels), 2622 * (1 + 1206 * 3))
        for length in (8, 40, len(whole) // 2, len(whole) - 20):
            with open(cut, "wb") as file:
                file.write(whole[:length])
            self.assertIn(skyroom("diff", shot, cut).returncode, (1, 2), "a file cut off")

    def test_wrong_scale(self):
        self.assertEqual(skyroom("screenshot", "SUI", "--scale", "0").returncode, 2)


if __name__ == "__main__":
    unittest.main()
