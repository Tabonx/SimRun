"""`simrun screenshot` (docs/cli.md).

make -j4 core test-apps && python3 -m unittest discover -s tests/cli
"""
import os
import shutil
import struct
import subprocess
import tempfile
import unittest
import zlib

from simrun import SUI, simrun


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
        self.folder = tempfile.mkdtemp(prefix="simrun-shot-", dir="/tmp")
        self.addCleanup(shutil.rmtree, self.folder)

    def path(self, name):
        return os.path.join(self.folder, name)


class Screenshot(Pictures):
    def test_any_reader_sees_the_same(self):
        self.addCleanup(simrun, "quit", "SUI")
        simrun("run", "--detach", "--headless", "--mute", SUI)
        shot, small = self.path("shot.png"), self.path("small.png")
        red = """const w = objc.send(objc.send("UIApplication", "sharedApplication"), "keyWindow");
                 const v = objc.send(objc.send("UIView", "alloc"), "init"), color = objc.send("UIColor", "colorWithRed:green:blue:alpha:", 1, 0.2, 0, 1);
                 objc.send(v, "setBackgroundColor:", color); objc.send(v, "setFrame:", { x: 0, y: 0, width: 402, height: 874 });
                 objc.send(w, "addSubview:", v); await app.waitForIdle()"""
        self.assertEqual(simrun("screenshot", "SUI", "-o", shot).returncode, 0)
        painted = simrun("eval", "SUI", red)
        self.assertEqual(painted.returncode, 0, painted.stderr)
        simrun("screenshot", "SUI", "--scale", "1", "-o", small)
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

    def test_wrong_scale(self):
        self.assertEqual(simrun("screenshot", "SUI", "--scale", "0").returncode, 2)


if __name__ == "__main__":
    unittest.main()
