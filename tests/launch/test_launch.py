"""Launches from a template (docs/launch.md): the fork is the app that was asked for, as it is on disk now.

make -j4 core test-apps && python3 -m unittest discover -s tests/launch
"""
import concurrent.futures
import json
import os
import pathlib
import plistlib
import re
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import time
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "cli"))
from skyroom import FAIL_TEST, SANDBOX, running, skyroom, skyroom_json  # noqa: E402


def processes():
    """{pid: (parent, command)}"""
    lines = subprocess.run(["ps", "-axo", "pid=,ppid=,comm="], capture_output=True, text=True).stdout.splitlines()
    return {int(pid): (int(parent), command) for pid, parent, command in (line.split(None, 2) for line in lines)}


def until(condition, seconds=10):
    end = time.monotonic() + seconds
    while not condition() and time.monotonic() < end:
        time.sleep(0.05)
    return condition()


class Templates(unittest.TestCase):
    def setUp(self):
        self.folder = pathlib.Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.folder)
        self.app = self.folder / "Launched.app"
        shutil.copytree(FAIL_TEST, self.app)
        self.binary = plistlib.loads((self.app / "Info.plist").read_bytes())["CFBundleExecutable"]
        self.executable = str(self.app / self.binary).removeprefix("/private")
        self.library = self.folder / "report.dylib"
        self.build_library(1)
        self.addCleanup(skyroom, "stop")

    def build_library(self, build):
        subprocess.run(["xcrun", "-sdk", "iphonesimulator", "clang", "-target", "arm64-apple-ios15.0-simulator", "-dynamiclib", "-framework", "CoreFoundation",
                        f"-DBUILD={build}", str(HERE / "report.c"), "-o", str(self.library)], check=True)

    def launch(self, *args, profile="default", nice=0, **environment):
        """(the reply, what report.dylib said)"""
        done = subprocess.run(["nice", "-n", str(nice), SANDBOX, "run", "--json", "--detach", "--headless", "--mute", "-p", profile, "--insert", str(self.library),
                               str(self.app), *args], capture_output=True, text=True, timeout=120, env={**os.environ, **environment})
        reply = json.loads(done.stdout)
        self.assertEqual(done.returncode, 0, reply)
        lines = pathlib.Path(reply["log"]).read_text(errors="replace").splitlines()
        report = [json.loads(line[7:]) for line in lines if line.startswith("REPORT ")][-1]
        self.assertEqual(report["pid"], reply["pid"])
        return reply, report

    def templates(self):
        return {pid for pid, (_, command) in processes().items() if command == f"skyroom: ready to launch {self.binary}"}

    def assertForked(self, pid):
        self.assertIn(processes()[pid][0], self.templates())

    def text(self, pid):
        return skyroom("eval", str(pid), "app.snapshot()").stdout

    def test_each_app_gets_its_own(self):
        first = self.launch("one", profile="a", LAUNCH_WORD="alpha")[1]
        second = self.launch("two", profile="b", LAUNCH_WORD="beta")[1]
        self.assertForked(first["pid"])
        self.assertForked(second["pid"])
        self.assertEqual(len(self.templates()), 1)
        self.assertEqual([(r["last"], r["word"]) for r in (first, second)], [("one", "alpha"), ("two", "beta")])
        self.assertNotEqual(first["home"], second["home"])
        self.assertEqual([r["temporary"] for r in (first, second)], [r["home"] + "/tmp/" for r in (first, second)])

    def test_ps_tells_them_apart(self):
        self.launch("one")
        pid = self.launch("two", profile="b")[0]["pid"]
        shown = subprocess.run(["ps", "-o", "command=", "-p", str(pid)], capture_output=True, text=True).stdout.split()
        self.assertEqual(shown, [self.executable, "two"])
        self.assertEqual(len(self.templates()), 1)

    def test_same_as_a_spawned_app(self):
        forked = self.launch("same", profile="a", nice=5)[1]   # starts the server, which stays nice
        self.assertForked(forked["pid"])
        spawned = self.launch("same", profile="b", SKYROOM_TEMPLATES="0")[1]
        self.assertNotIn(processes()[spawned["pid"]][0], self.templates())
        for differs in ("pid", "home", "temporary"):
            del forked[differs], spawned[differs]
        spawned["variables"] -= 1   # SKYROOM_TEMPLATES
        self.assertEqual(forked, spawned)
        self.assertEqual(forked["priority"], 46)   # approle.h: less, and it waits behind everything on a busy Mac

    def test_rebuilt_app(self):
        old, _ = self.launch()
        self.assertIn("Still here", self.text(old["pid"]))
        binary = self.app / self.binary
        code = binary.read_bytes()
        self.assertIn(b"Still here", code)
        for text in (b"Now patched", b"Written over"):
            replacement = code.replace(b"Still here", text[:10])
            if text.startswith(b"Now"):   # as a linker does it, and as cp does
                binary.unlink()
            binary.write_bytes(replacement)
            binary.chmod(0o755)
            subprocess.run(["codesign", "-fs", "-", str(self.app)], check=True, capture_output=True)
            skyroom("quit", str(old["pid"]))
            old, _ = self.launch()
            self.assertIn(text[:10].decode(), self.text(old["pid"]))
            self.assertForked(old["pid"])

    def test_rebuilt_library(self):
        self.assertEqual(self.launch()[1]["build"], 1)
        self.build_library(2)
        self.assertEqual(self.launch(profile="b")[1]["build"], 2)

    def built(self, **request):
        environment = dict(re.findall(r"export (\w+)=(.*)", skyroom("env").stdout))
        with socket.socket(socket.AF_UNIX) as server:
            server.settimeout(10)
            server.connect(environment["SKYROOMD_SOCKET"])
            message = plistlib.dumps({"action": "built", **request}, fmt=plistlib.FMT_BINARY)
            server.sendall(struct.pack("=I", len(message)) + message)
            size, = struct.unpack("=I", server.recv(4, socket.MSG_WAITALL))
            return plistlib.loads(server.recv(size, socket.MSG_WAITALL))

    def renewed(self, old):
        self.assertTrue(until(lambda: self.templates() and not self.templates() & old), "no new template")
        return self.templates()

    def test_build_readies_the_next_launch(self):
        app, report = self.launch()
        old = self.templates()
        self.assertEqual(self.built(products=str(self.folder)), {"ok": True})
        self.assertEqual(self.templates(), old)   # nothing changed
        skyroom("quit", str(app["pid"]))
        self.build_library(2)
        for folder in (f"{self.folder}/Other", str(self.folder)[:-1]):
            self.assertEqual(self.built(products=folder), {"ok": True})
        self.assertEqual(self.built()["code"], "usage")
        time.sleep(0.5)
        self.assertEqual(self.templates(), old)
        self.built(products=str(self.folder))
        ready = self.renewed(old)
        app, report = self.launch()
        self.assertEqual(report["build"], 2)
        self.assertEqual(self.templates(), ready)
        self.assertForked(app["pid"])

    def test_build_after_the_template_was_readied(self):
        self.launch()
        for build in (2, 3, 4):
            self.build_library(build)
            self.built(products=str(self.folder))
        self.build_library(5)
        self.assertEqual(self.launch(profile="b")[1]["build"], 5)

    def test_readied_while_a_library_was_missing(self):
        app, _ = self.launch()
        skyroom("quit", str(app["pid"]))
        old = self.templates()
        self.library.unlink()
        self.built(products=str(self.folder))
        self.renewed(old)
        self.build_library(2)
        for profile in ("b", "c"):
            app, report = self.launch(profile=profile)
            self.assertEqual(report["build"], 2)
            self.assertForked(app["pid"])

    def test_libraries_that_are_not_loaded_from_their_path(self):
        for library in ("/usr/lib/libRPAC.dylib", "/usr/lib/libMainThreadChecker.dylib", f"{self.folder}/Unmounted/libNone.dylib"):
            with self.subTest(library):
                parents = []
                for _ in range(2):
                    _, reply = skyroom_json("run", "--detach", "--headless", "--mute", "--insert", library, str(self.app))
                    parents.append(processes()[reply["pid"]][0])
                    self.assertForked(reply["pid"])
                    skyroom("quit", str(reply["pid"]))
                self.assertEqual(*parents)

    def test_readied_from_a_broken_build(self):
        app, _ = self.launch()
        skyroom("quit", str(app["pid"]))
        old, binary = self.templates(), self.app / self.binary
        code = binary.read_bytes()
        binary.write_bytes(code[:4096])
        self.built(products=str(self.folder))
        self.assertTrue(until(lambda: not self.templates() & old))
        binary.unlink()
        binary.write_bytes(code)
        binary.chmod(0o755)
        self.build_library(2)
        app, report = self.launch()
        self.assertEqual(report["build"], 2)
        self.assertForked(app["pid"])

    def test_many_at_once(self):
        with concurrent.futures.ThreadPoolExecutor(6) as pool:
            reports = [r for _, r in pool.map(lambda n: self.launch(f"n{n}", profile=f"p{n}"), range(6))]
        self.assertEqual([r["last"] for r in reports], [f"n{n}" for n in range(6)])
        self.assertEqual(len({r["home"] for r in reports}), 6)
        self.assertEqual(len(self.templates()), 1)

    def test_many_end_while_skyroom_is_busy(self):
        apps = [self.launch(profile=f"p{n}")[0]["pid"] for n in range(7)]
        template, = self.templates()
        server = processes()[template][0]
        os.kill(server, signal.SIGSTOP)
        try:
            for pid in apps:
                self.assertForked(pid)
                os.kill(pid, signal.SIGKILL)
            self.assertTrue(until(lambda: not processes().keys() & set(apps)))
        finally:
            os.kill(server, signal.SIGCONT)
        self.assertTrue(until(lambda: not running()), running())

    def test_few_are_kept(self):
        for n in range(7):
            pid = self.launch(*["x"] * n)[0]["pid"]
            skyroom("quit", str(pid))
        self.assertTrue(until(lambda: len(self.templates()) <= 4), self.templates())
        skyroom("stop")
        self.assertTrue(until(lambda: not [c for _, c in processes().values() if self.binary in c]))

    def test_template_dies(self):
        app = self.launch()[0]["pid"]
        for pid in self.templates():
            os.kill(pid, signal.SIGKILL)
        self.assertIn("Still here", self.text(app))
        self.assertForked(self.launch(profile="b")[0]["pid"])
        self.assertEqual(skyroom("quit", str(app)).returncode, 0)
        self.assertTrue(until(lambda: app not in processes()))

    def test_app_killed_while_it_loads_accessibility(self):
        app = self.launch(SKYROOM_TEMPLATES="0")[0]["pid"]
        look = subprocess.Popen([SANDBOX, "eval", str(app), "app.snapshot()"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.4)
        os.kill(app, signal.SIGKILL)
        look.wait(30)
        self.assertFalse(self.launch()[1]["accessibility"])   # else each launch from now on loads it


if __name__ == "__main__":
    unittest.main()
