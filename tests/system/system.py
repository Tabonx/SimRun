"""What iOS does to an app, from the command line and in the app: SystemTest (SwiftUI) and SystemUIKit print an
"event: …" line for each thing that happens to them (docs/system.md).

make -j4 core test-apps && python3 -m unittest discover -s tests/system   (SKYROOM_TEST_RUNTIME: another runtime)
"""
import atexit
import json
import os
import struct
import subprocess
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "cli"))
from skyroom import ROOT, skyroom, skyroom_json  # noqa: E402

RUNTIME = os.environ.get("SKYROOM_TEST_RUNTIME")

skyroom("stop")   # one of an older build
atexit.register(skyroom, "stop")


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


class AppTest(unittest.TestCase):
    app = "SystemTest"
    products = os.path.join(ROOT, "build", "apps")

    def quit(self):
        skyroom("quit", self.app)

    def launch(self, *options, arguments=(), **env):
        self.start(*options, arguments=arguments, **env)
        self.addCleanup(self.quit)

    def share(self, *options):
        """The app as the tests of this class before left it, or launched if it ended; whether it is the one from before."""
        cls = type(self)
        running = self.described()
        again = running is not None and running["pid"] == getattr(cls, "shared", None)
        if not again:
            self.start(*options)
            cls.shared = self.described()["pid"]
            cls.shared_log = self.log_path
            cls.addClassCleanup(skyroom, "quit", self.app)
        self.log_path = cls.shared_log
        self.log_start, self.seen = os.path.getsize(self.log_path), 0
        return again

    def start(self, *options, arguments=(), **env):
        self.quit()
        path = os.path.join(self.products, f"{self.app}.app")
        done = skyroom("run", "--json", "--detach", "--headless", "--mute", *(["-r", RUNTIME] if RUNTIME else []), *options, path, *arguments,
                      env={**os.environ, **env})
        self.assertEqual(done.returncode, 0, done.stdout)
        self.log_path = json.loads(done.stdout)["log"]
        self.log_start = self.seen = 0

    def do(self, command, *args, status=0):
        done = skyroom(command, self.app, *args)
        self.assertEqual(done.returncode, status, done.stdout + done.stderr)
        return done.stdout + done.stderr

    def eval(self, script):
        return self.do("eval", script).rstrip("\n")

    def tap(self, button):
        self.eval(f"app.getByRole('button', {{ name: {button!r}, exact: true }}).tap()")

    def log(self):
        with open(self.log_path, errors="replace") as f:
            f.seek(self.log_start)
            return f.read()

    def events(self):
        """those since the last call"""
        lines = [line[7:] for line in self.log().splitlines() if line.startswith("event: ")]
        new, self.seen = lines[self.seen:], len(lines)
        return new

    def wait(self, event, seconds=10):
        """the events up to and with `event`"""
        got, start = [], time.time()
        while event not in got:
            if time.time() - start > seconds:
                self.fail(f"no {event!r} in {got}, on the screen:\n{skyroom('eval', self.app, 'app.snapshot()').stdout}\nits log:\n{self.log()[-1500:]}")
            got += self.events()
            time.sleep(0.05)
        return got

    def described(self):
        return next((app for app in skyroom_json("list")[1]["apps"] if app["name"] == self.app), None)

    def suspended(self):
        return self.described().get("suspended", False)

    def wait_until(self, what, seconds=10, every=0.05):
        start = time.time()
        while not what():
            self.assertLess(time.time() - start, seconds)
            time.sleep(every)
