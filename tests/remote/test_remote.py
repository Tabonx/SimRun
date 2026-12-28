"""What a phone gets of the runs and may do with them, and what somebody without the link can't (docs/remote.md).

make -j4 core test-apps test-programs && python3 -m unittest discover -s tests/remote
"""
import hashlib
import hmac
import json
import os
import queue
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APPS = os.path.join(ROOT, "build", "apps")
SETTINGS = f"dev.simrun.test.remote{os.getpid()}"   # its own, not those of the person's SimRun
IDLE = 3


def setUpModule():
    global directory, app, environment, port, crasher
    directory = os.path.realpath(tempfile.mkdtemp(prefix="simrun-remote-", dir="/tmp"))
    unittest.addModuleCleanup(shutil.rmtree, directory, ignore_errors=True)
    app = os.path.join(directory, "SimRun.app")
    subprocess.run(["ditto", os.path.join(ROOT, "build", "SimRun.app"), app], check=True)
    rename(os.path.join(app, "Contents", "Helpers", "SimRun.app"), "Contents/Info.plist", CFBundleIdentifier=SETTINGS + ".server")
    rename(app, "Contents/Info.plist", CFBundleIdentifier=SETTINGS)
    crasher = os.path.join(directory, "Crasher.app")   # macOS stops writing crash reports at 25 for one name
    shutil.copytree(os.path.join(APPS, "FailTest.app"), crasher)
    name = f"Crasher{os.getpid()}"
    os.rename(os.path.join(crasher, "FailTest"), os.path.join(crasher, name))
    rename(crasher, "Info.plist", CFBundleExecutable=name, CFBundleDisplayName="Crasher")
    with socket.socket() as free:
        free.bind(("", 0))
        port = free.getsockname()[1]
    environment = {**os.environ, "SIMRUND_SOCKET": os.path.join(directory, "s.sock"), "SIMRUN_DATA": os.path.join(directory, "data"),
                   "SIMRUND_LOG": os.path.join(directory, "simrund.log"), "SIMRUN_SERVER": os.path.join(app, "Contents", "MacOS", "SimRun"),
                   "SIMRUN_REMOTE_PORT": str(port), "SIMRUN_REMOTE_ICE": "[]", "SIMRUND_IDLE": str(IDLE), "SIMRUN_HEADLESS": "1", "AUDIO_MUTE": "1"}
    os.mkdir(environment["SIMRUN_DATA"])
    unittest.addModuleCleanup(subprocess.run, ["defaults", "delete", SETTINGS], capture_output=True)
    unittest.addModuleCleanup(simrun, "stop")


def older():
    """A SimRun of another version, with the same settings and socket."""
    other = os.path.join(directory, "older", "SimRun.app")
    if not os.path.exists(other):
        subprocess.run(["ditto", app, other], check=True)
    return other


def rename(bundle, info, **values):
    for key, value in values.items():
        subprocess.run(["plutil", "-replace", key, "-string", value, os.path.join(bundle, info)], check=True)
    subprocess.run(["codesign", "-f", "-s", "-", bundle], check=True, capture_output=True)


def simrun(*args, of=None):
    of = of or app
    return subprocess.run([os.path.join(of, "Contents", "Helpers", "simrun"), *args], env={**environment, "SIMRUN_SERVER": os.path.join(of, "Contents", "MacOS", "SimRun")}, capture_output=True, text=True, timeout=120)


def answer(*args):
    done = simrun(*args, "--json")
    if done.returncode:
        raise AssertionError(done.stderr or done.stdout)
    return json.loads(done.stdout)


def launch(path, *args):
    done = simrun("run", "--detach", "--headless", "--mute", "--json", path, *args)
    return json.loads(done.stdout)


def serves():
    with socket.socket(socket.AF_UNIX) as s:
        return s.connect_ex(environment["SIMRUND_SOCKET"]) == 0


def ask(path, authorization, message=None):
    request = urllib.request.Request(f"http://localhost:{port}{path}", data=message and message.encode(), headers=authorization and {"Authorization": authorization} or {})
    try:
        with urllib.request.urlopen(request, timeout=10) as reply:
            return reply.status, reply.read().decode()
    except urllib.error.HTTPError as error:
        with error:
            return error.code, error.read().decode()


def signature(link, path, message=""):
    return "SimRun " + hmac.new(link.partition("#")[2].encode(), f"{path}\n{message}".encode(), hashlib.sha256).hexdigest()


class Page:
    def __init__(self, link):
        self.process = subprocess.Popen([os.path.join(ROOT, "build", "tests", "remotetest"), link], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.messages, self.passed = queue.Queue(), []
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self.process.stdout:
            self.messages.put(json.loads(line))

    def send(self, t, **message):
        self.process.stdin.write(json.dumps({"t": t, **message}) + "\n")
        self.process.stdin.flush()

    def get(self, t, like=lambda m: True, within=20):
        """The next message of this kind. Those it passes by can still be asked for."""
        until, passed = time.time() + within, self.passed
        self.passed = []
        while True:
            try:
                m = passed.pop(0) if passed else self.messages.get(timeout=max(until - time.time(), 0.01))
            except queue.Empty:
                raise AssertionError(f"no {t}, but {[{k: v for k, v in m.items() if k != 'jpeg'} for m in self.passed]}") from None
            if m["t"] == t and like(m):
                self.passed += passed
                return m
            self.passed.append(m)

    def close(self):
        self.process.stdin.close()
        self.process.wait(10)
        self.process.stdout.close()


class Phone(unittest.TestCase):
    def setUp(self):
        self.link = answer("remote", "on")["localLink"]

    def page(self):
        page = Page(self.link)
        self.addCleanup(page.close)
        return page

    def launch(self, *args):
        run = launch(*args)
        self.assertIn("pid", run, run)
        self.addCleanup(simrun, "quit", str(run["pid"]))
        return run

    def shown(self, page, name):
        return next(r for r in page.get("runs", lambda m: any(r["name"] == name for r in m["runs"]))["runs"] if r["name"] == name)

    def test_only_the_page_without_the_link(self):
        self.assertEqual(ask("/", None)[0], 200)
        key = self.link.partition("#")[2]
        for authorization in None, "Bearer " + key, "SimRun " + key, signature("#" + "0" * 32, "/api/ice"), signature(self.link, "/"):
            for path in "/api/ice", "/api/apps", "/api/connect":
                self.assertEqual(ask(path, authorization)[0], 401, path)
        self.assertEqual(ask("/api/ice", signature(self.link, "/api/ice")), (200, '{"iceServers":[]}'))

    def test_an_offer_that_somebody_overheard_is_no_use(self):
        offer = json.dumps({"sdp": "v=0"})
        signed = signature(self.link, "/api/connect", offer)
        self.assertEqual(ask("/api/connect", signed, offer + " ")[0], 401)
        self.assertEqual(ask("/api/connect", signed, offer)[0], 500)   # taken, and no offer that WebRTC understands
        self.assertEqual(ask("/api/connect", signed, offer)[0], 400)

    def test_a_new_link_ends_the_old_one(self):
        page = self.page()
        page.get("runs")
        new = answer("remote", "new-link")
        self.assertTrue(new["enabled"])
        self.assertEqual(page.get("bye")["reason"], "There is a new link.")
        self.assertEqual([ask("/api/ice", signature(link, "/api/ice"))[0] for link in (self.link, new["localLink"])], [401, 200])

    def test_an_agents_run_is_looked_at_until_taken_over(self):
        run = str(self.launch(os.path.join(APPS, "SUI.app"))["pid"])
        dark = lambda: simrun("eval", run, "app.settings().appearance").stdout.strip()
        page = self.page()
        shown = self.shown(page, "SUI")
        self.assertTrue(shown["agent"])
        page.send("open", run=shown["id"])
        self.assertEqual(page.get("control")["on"], False)
        page.get("screen")
        before = dark()
        page.send("appearance")
        page.send("relaunch", run=shown["id"])
        self.assertEqual(page.get("relaunched")["text"], "Take over first.")
        self.assertEqual(dark(), before)
        toggle = json.loads(simrun("eval", run, "app.getByRole('switch').boundingBox()").stdout)
        on = lambda: simrun("eval", run, "app.getByRole('switch').isChecked()").stdout.strip()

        def tap():
            for p in 0, 2:
                page.send("touch", p=p, x=toggle["x"] + toggle["width"] - 30, y=toggle["y"] + toggle["height"] / 2)
                time.sleep(0.1)
            time.sleep(0.5)

        was = on()
        tap()
        self.assertEqual(on(), was)
        page.send("control", on=1)
        self.assertEqual(page.get("control")["on"], True)
        tap()
        self.assertNotEqual(on(), was)
        page.send("appearance")
        for _ in range(50):
            if dark() != before:
                break
            time.sleep(0.1)
        self.assertNotEqual(dark(), before)
        page.send("frames")
        self.assertGreater(page.get("frames")["count"], 0)
        page.send("control", on=0)
        self.assertEqual(page.get("control")["on"], False)

    def test_a_relaunch_goes_on_as_the_app_was(self):
        self.launch(os.path.join(APPS, "SUI.app"))
        dark = lambda: simrun("eval", "SUI", "app.settings().appearance").stdout.strip()
        page = self.page()
        run = self.shown(page, "SUI")["id"]
        page.send("open", run=run)
        page.send("control", on=1)
        page.get("control", lambda m: m["on"])
        was = dark()
        page.send("appearance")
        changed = dark()
        for _ in range(50):
            if changed != was:
                break
            time.sleep(0.1)
            changed = dark()
        page.send("relaunch", run=run)
        question = page.get("ask")
        self.assertEqual(question["title"], "Relaunch SUI?")
        page.send(**question["then"])
        again = page.get("relaunched")
        self.addCleanup(simrun, "quit", "SUI")
        self.assertNotIn(again["as"], (None, run))
        self.assertNotEqual(changed, was)
        self.assertEqual(dark(), changed)

    def test_quitting_an_agents_run_asks_and_the_page_leaves_it(self):
        self.launch(os.path.join(APPS, "SUI.app"))
        page = self.page()
        run = self.shown(page, "SUI")["id"]
        page.send("open", run=run)
        page.get("control")
        page.send("quit-unused", runs=[run])
        self.assertIn("Kept running", page.get("say")["text"])
        page.send("quit", run=run)
        question = page.get("ask")
        self.assertEqual((question["title"], question["then"]), ("Quit SUI?", {"t": "quit", "run": run, "sure": True}))
        page.send(**question["then"])
        self.assertEqual(page.get("ended")["run"], run)
        page.get("runs", lambda m: not m["runs"])
        page.send("touch", p=0, x=10, y=10)   # goes nowhere
        page.send("open", run=run)
        self.assertEqual(page.get("ended")["run"], run)

    def test_a_crash_is_news_until_it_is_opened_here_or_on_the_mac(self):
        page = self.page()
        for opened_on_the_mac in False, True:
            launch(crasher, "abort")
            crash = page.get("runs", lambda m: m["crashes"])["crashes"][0]
            self.assertEqual((crash["name"], crash["agent"]), ("Crasher", True))
            if opened_on_the_mac:
                subprocess.run(["defaults", "write", SETTINGS, "SeenCrashes", "-array-add", crash["id"]], check=True)
                subprocess.run(["notifyutil", "-p", "dev.simrun.changed"], check=True, capture_output=True)
            else:
                page.send("crash", run=crash["id"])
                self.assertIn("SIGABRT", page.get("crash")["why"])
                page.send("log", run=crash["id"])
                self.assertIn("FailTest: abort", page.get("log")["text"])
            page.get("runs", lambda m: not m["crashes"])
            seen = subprocess.run(["defaults", "read", SETTINGS, "SeenCrashes"], capture_output=True, text=True).stdout
            self.assertIn(crash["id"], seen)
        page.send("crash", run="../../etc")
        self.assertEqual(page.get("crash"), {"t": "crash", "id": "../../etc"})

    def test_what_a_page_asks_first_waits_for_the_records(self):
        def alone():   # what the server has read goes with the last page
            for _ in range(100):
                if not answer("remote")["viewers"]:
                    return Page(self.link)
                time.sleep(0.1)
            self.fail("a page is still connected")

        launch(crasher, "abort")
        self.launch(os.path.join(APPS, "SUI.app"))
        page = alone()
        crash = page.get("runs", lambda m: m["crashes"])["crashes"][0]["id"]
        run = self.shown(page, "SUI")["id"]
        page.send("crash", run=crash)
        page.get("crash")
        page.close()
        for first, reply, field in (("crash", "crash", "why"), ("log", "log", "text"), ("quit", "ask", "then")):
            page = alone()
            page.send(first, run=run if first == "quit" else crash)
            self.assertIn(field, page.get(reply), first)
            page.close()

    def test_a_stop_is_kept_whichever_server_there_is(self):
        stopped = environment["SIMRUND_SOCKET"] + ".stopped"
        simrun("stop")
        for server in "older", "none":
            if server == "older":
                self.assertEqual(simrun("remote", "on", of=older()).returncode, 0)
            else:
                os.unlink(stopped)
            self.assertEqual(simrun("stop", "SUI").returncode, 2)   # quit was meant
            self.assertEqual(os.path.exists(stopped), False)
            done = simrun("stop")
            self.assertEqual((done.returncode, done.stdout), (0, "not running\n"), server)
            self.assertFalse(serves())
            self.assertTrue(os.path.exists(stopped), server)

    def test_off_is_kept_by_a_server_that_does_not_serve_the_page(self):
        simrun("stop")
        self.launch(os.path.join(APPS, "SUI.app"))
        self.assertFalse(answer("remote")["enabled"])
        answer("remote", "off")
        self.assertEqual(subprocess.run(["defaults", "read", SETTINGS, "SRRemoteControlEnabled"], capture_output=True, text=True).stdout, "0\n")

    def test_the_server_stays_for_the_phone_until_somebody_stops_it(self):
        stopped = environment["SIMRUND_SOCKET"] + ".stopped"
        time.sleep(IDLE * 2)
        self.assertTrue(serves())
        simrun("stop")
        self.assertTrue(os.path.exists(stopped))
        answer("remote", "on")
        self.assertFalse(os.path.exists(stopped))
        answer("remote", "off")
        time.sleep(IDLE * 2)
        self.assertFalse(serves())
        self.assertFalse(os.path.exists(stopped))


if __name__ == "__main__":
    unittest.main()
