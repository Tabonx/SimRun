"""An app that does the same each time: its clock, random numbers, network and saved data (docs/determinism.md).

make -j4 core build/apps/RepeatTest.app && python3 -m unittest discover -s tests/determinism
"""
import concurrent.futures
import gzip
import hashlib
import http.server
import json
import os
import re
import sys
import tempfile
import threading
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "cli"))
from skyroom import ROOT, skyroom, skyroom_json  # noqa: E402

APP = os.path.join(ROOT, "build", "apps", "RepeatTest.app")
MANUAL = ["--clock", "manual", "--date", "2031-05-06T07:08:00Z", "--time-zone", "UTC", "--seed", "5"]


class Server(http.server.BaseHTTPRequestHandler):
    """/count: how many requests there were; /slow: the same after 2 s; /moved: a redirect to it; /signed-in: one with a token; /pages: links to others; /busy: 503; anything
    else: 404. A POST: what was sent, as compressed JSON."""
    count = 0

    def do_GET(self):
        Server.count += 1
        if self.path == "/slow":
            time.sleep(2)
        self.send_response({"/count": 200, "/slow": 200, "/count?access_token=secret-query": 200, "/pages": 200, "/moved": 302, "/signed-in": 302, "/busy": 503}.get(self.path, 404))
        if self.path == "/moved":
            self.send_header("Location", "/count")
        if self.path == "/pages":
            self.send_header("Link", '<http://a/b?api_key=secret-key>; rel="next", <http://a/b?page=9&sig=secret-sig>; rel="last"')
        if self.path == "/signed-in":
            self.send_header("Location", "/count?access_token=secret-query#id_token=secret-fragment")
        self.send_header("Set-Cookie", "session=secret-cookie")
        body = f"answer {Server.count}".encode()
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        sent = self.rfile.read(int(self.headers["Content-Length"])).decode()
        body = gzip.compress(json.dumps({"sent": sent, "type": self.headers["Content-Type"], "token": self.headers["Authorization"]}).encode())
        self.send_response(201)
        self.send_header("Content-Encoding", "gzip")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class RepeatTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server)
        cls.url = f"http://127.0.0.1:{cls.server.server_port}"
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.files = tempfile.TemporaryDirectory()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.files.cleanup()

    def tearDown(self):
        skyroom("quit", "RepeatTest")

    def path(self, name):
        return os.path.join(self.files.name, name)

    def launch(self, *options, path="/count", arguments=()):
        status, app = skyroom_json("run", "--detach", "--headless", "--mute", *options, APP, self.url + path, *arguments)
        self.assertEqual(status, 0, app)

    def eval(self, script):
        done = skyroom("eval", "RepeatTest", script)
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout.rstrip("\n")

    def press(self, button, label, wait=""):
        return self.eval(f"await app.getByRole('button', {{ name: '{button}' }}).tap({{ timeout: 50000 }}); {wait}; return app.getByTestId('{label}').text()")

    def screen(self):
        file = self.path("screen.png")
        self.assertEqual(skyroom("screenshot", "RepeatTest", "-o", file).returncode, 0)
        with open(file, "rb") as f:
            return hashlib.sha256(f.read()).hexdigest()


class Clock(RepeatTest):
    def race(self, wait):
        """The times at which everything that waits was done, in ms."""
        return {name: float(at) * 1000 for name, at in re.findall(r"(\S+) (\d+\.\d+)", self.press("Race", "race", wait))}

    def test_manual(self):
        self.launch(*MANUAL)
        before = float(self.eval("return app.clock.now().getTime()"))
        time.sleep(1)
        self.assertEqual(float(self.eval("return app.clock.now().getTime()")), before)
        self.assertRegex(self.press("Tell the time", "time"), r"^2031-05-06 07:08:0\d Z$")
        started = time.monotonic()
        times = self.race("await app.clock.runFor('00:02')")
        self.assertEqual(list(times), ["Timer", "asyncAfter", "Task.sleep", "Thread.sleep", "semaphore", "animate"])
        for (name, at), due in zip(times.items(), [1000, 1100, 1200, 1300, 1350, 1400]):
            self.assertTrue(due - 1 <= at < due + 20, (name, at))
        started = time.monotonic()
        self.eval("await app.clock.runFor('01:00:00')")
        self.assertLess(time.monotonic() - started, 60)

    def test_jump_and_dates(self):
        self.launch(*MANUAL)
        jumped = self.eval("const before = app.clock.now(); await app.clock.fastForward(3600000); return app.clock.now() - before")
        self.assertTrue(3600000 <= float(jumped) < 3601000, jumped)
        self.eval("await app.clock.setFixedTime('2040-01-02T03:04:05Z')")
        self.assertEqual(self.press("Tell the time", "time", "await app.clock.runFor(5000)"), "2040-01-02 03:04:05 Z")

    def test_films_every_frame(self):
        self.launch(*MANUAL)
        self.film_race()

    def test_films_frames_that_are_held_up(self):
        self.launch(*MANUAL, arguments=["held-up"])
        self.film_race()

    def test_films_every_frame_once_paused(self):
        def film(profile):
            self.addCleanup(skyroom, "quit", "RepeatTest", *profile)
            self.launch("--clock", "jump", *profile)
            self.film_race(*profile, first="app.clock.pause(); ")
        with concurrent.futures.ThreadPoolExecutor() as pool:   # so many that SkyRoom takes their frames late
            list(pool.map(film, [("-p", f"film{i}") for i in range(6)]))

    def film_race(self, *profile, first=""):
        video, sheet = [self.path("".join(profile) + name) for name in ("race.mp4", "race.png")]
        status, reply = skyroom_json("eval", "RepeatTest", *profile, "--video", video, "--sheet", sheet,
                                    first + "await app.getByRole('button', { name: 'Race' }).tap(); await app.clock.runFor('00:02')")
        self.assertEqual(status, 0, reply)
        film = reply["recording"]
        self.assertGreaterEqual(film["seconds"], 1.4)
        self.assertGreaterEqual(film["frames"], 1.4 * 60)
        self.assertLessEqual(film["frames"], film["seconds"] * 60 + 2)
        self.assertGreater(min(os.path.getsize(video), os.path.getsize(sheet)), 0)

    def test_sleeps_end(self):
        self.launch(*MANUAL)
        # each is over 500 ns after a timer: the clock goes that much further than a timer is due, so it stands right at the end
        slept = self.eval("const before = app.clock.now(); for (let i = 0; i < 50; i++) { const s = 0.01 + i * 1e-8; setTimeout(() => {}, s * 1000 - 0.0005); "
                          "objc.send('NSThread', 'sleepForTimeInterval:', s) } return app.clock.now() - before")
        self.assertEqual(slept, "500")
        self.eval("objc.send(objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'rootViewController'), 'waitForNap')")

    def test_films_a_touch_the_same_each_time(self):
        sheets = []
        for i in range(2):
            self.launch(*MANUAL)
            sheet = self.path(f"touch{i}.png")
            self.eval("await app.waitForIdle()")
            status, reply = skyroom_json("eval", "RepeatTest", "--sheet", sheet, "await app.swipe(100, 700, 300, 700, { duration: 300 }); await app.clock.runFor(1000)")
            self.assertEqual(status, 0, reply)
            self.assertLessEqual(reply["recording"]["frames"], reply["recording"]["seconds"] * 60 + 2)
            with open(sheet, "rb") as f:
                sheets.append(f.read())
            skyroom("quit", "RepeatTest")
        self.assertEqual(*sheets)

    def test_faster(self):
        self.launch("--clock", "10", "--date", "2020-02-29", "--time-zone", "America/New_York")
        now = "return app.clock.now().getTime()"
        before, started = float(self.eval(now)), time.monotonic()
        times = self.race("await expect(app.getByTestId('race')).toContainText('frames')")
        self.assertGreater((float(self.eval(now)) - before) / 1000 / (time.monotonic() - started), 5)
        self.assertGreaterEqual(times["animate"], 1399)
        self.assertRegex(self.press("Tell the time", "time"), r"^2020-02-29 00:0\d:\d\d -05:00$")

    def test_timers(self):
        self.launch(*MANUAL)
        self.assertEqual(self.eval("return app.clock.timers('02:00:00').filter(t => t.in > 3000000).length"), "0", "one was cancelled")

    def test_web_views_keep_real_time(self):
        self.addCleanup(skyroom, "quit", "WebTest")
        app = os.path.join(ROOT, "build", "apps", "WebTest.app")
        self.assertEqual(skyroom("run", "--detach", "--headless", "--mute", "--clock", "100", app).returncode, 0)
        deadline = time.monotonic() + 30
        seen = self.look()
        while "JavaScript ran" not in seen and time.monotonic() < deadline:
            seen = self.look()
        self.assertIn("JavaScript ran", seen)

    def look(self):
        done = skyroom("eval", "WebTest", "app.snapshot()")
        self.assertEqual(done.returncode, 0, done.stderr)
        return done.stdout

    def test_jumps_over_what_is_only_waited_for(self):
        self.launch("--clock", "jump", path="/slow")
        started = time.monotonic()
        times = self.race("await expect(app.getByTestId('race')).toContainText('frames')")
        for (name, at), due in zip(times.items(), [1000, 1100, 1200, 1300, 1350, 1400]):
            self.assertTrue(due - 1 <= at < due + 300, (name, at))
        self.eval("await sleep(60000)")
        self.assertLess(time.monotonic() - started, 30)

    def test_jump_waits_for_the_network(self):
        self.launch("--clock", "jump", path="/slow")   # the request times out after 30 s
        self.assertRegex(self.press("Fetch", "response", "await sleep(60000)"), "^200 answer")

    def test_jump_gives_up_in_real_time(self):
        self.launch("--clock", "jump")
        started = time.monotonic()
        self.eval("await app.getByText('nothing').waitFor({ timeout: 3000 }).catch(() => {})")
        self.assertGreaterEqual(time.monotonic() - started, 3)

    def test_needs_a_clock_of_its_own(self):
        self.launch()
        done = skyroom("eval", "RepeatTest", "app.clock.now()")
        self.assertEqual(done.returncode, 1)
        self.assertIn("--clock manual", done.stderr)


class Repeats(RepeatTest):
    def run_once(self, *options):
        self.launch(*MANUAL, "-p", "repeats", *options)
        seen = [self.screen()]
        for button, label, wait in [("Draw lots", "lots", ""), ("Fetch", "response", "await app.waitForIdle()"),
                                    ("Race", "race", "await app.clock.runFor(700)"), ("Tell the time", "time", "await app.clock.runFor(1000)")]:
            seen += [self.press(button, label, wait), self.screen()]
        skyroom("quit", "RepeatTest")
        return seen

    def test_same_pixels(self):
        file = self.path("repeats.har")
        self.run_once("--record", file)
        first = self.run_once("--replay", file)
        self.assertEqual(self.run_once("--replay", file), first)

    def test_seeds_differ(self):
        self.launch("--seed", "1")
        one = self.press("Draw lots", "lots")
        skyroom("quit", "RepeatTest")
        self.launch("--seed", "2")
        self.assertNotEqual(self.press("Draw lots", "lots"), one)


class Network(RepeatTest):
    def fetch(self):
        return self.press("Fetch", "response", "await expect(app.getByTestId('response')).not.toContainText('…')")

    def test_record_and_replay(self):
        file = self.path("moved.har")
        self.launch("--record", file, path="/moved")
        answers = [self.fetch(), self.fetch()]
        skyroom("quit", "RepeatTest")
        with open(file) as f:
            text = f.read()
        self.assertNotIn("secret", text)
        self.assertEqual([e["response"]["status"] for e in json.loads(text)["log"]["entries"]], [302, 200] * 2)
        asked = Server.count
        self.launch("--replay", file, path="/moved")
        self.assertEqual([self.fetch(), self.fetch()], answers)
        self.assertEqual(Server.count, asked)
        skyroom("quit", "RepeatTest")
        self.launch("--replay", file, path="/other")
        self.assertIn("error", self.fetch())
        self.assertEqual(Server.count, asked)

    def test_a_recorded_redirect_has_no_credentials(self):
        file = self.path("signed-in.har")
        self.launch("--record", file, path="/signed-in")
        answer = self.fetch()
        self.assertRegex(answer, r"^200 answer")
        skyroom("quit", "RepeatTest")
        with open(file) as f:
            text = f.read()
        self.assertNotIn("secret", text)
        moved = json.loads(text)["log"]["entries"][0]["response"]
        self.assertEqual(moved["redirectURL"], "/count?access_token=REDACTED#id_token=REDACTED")
        self.assertIn({"name": "Location", "value": moved["redirectURL"]}, moved["headers"])
        self.launch("--replay", file, path="/signed-in")
        self.assertEqual(self.fetch(), answer)

    def test_replays_links_without_their_credentials(self):
        file = self.path("pages.har")
        self.launch("--record", file, path="/pages")
        answer = self.fetch()
        self.assertIn("secret-key", answer)
        skyroom("quit", "RepeatTest")
        with open(file) as f:
            self.assertNotIn("secret", f.read())
        self.launch("--replay", file, path="/pages")
        self.assertEqual(self.fetch(), answer.replace("secret-key", "REDACTED").replace("secret-sig", "REDACTED"))

    def test_replays_a_url_that_another_tool_wrote_unescaped(self):
        file = self.path("raw.har")
        with open(file, "w") as f:
            json.dump({"log": {"entries": [{"request": {"method": "GET", "url": self.url + "/a|b?c={d}"},
                                            "response": {"status": 200, "headers": [], "content": {"text": "raw"}}}]}}, f)
        self.launch("--replay", file, path="/a|b?c={d}")
        self.assertEqual(self.fetch(), "200 raw")

    def test_replays_and_records_the_rest(self):
        both = ["--record", self.path("cache.har"), "--replay", self.path("cache.har")]

        def ask(path):
            self.launch(*both, path=path)
            answer = self.fetch()
            skyroom("quit", "RepeatTest")
            return answer, Server.count
        first = ask("/count")
        self.assertRegex(first[0], "^200")
        self.assertEqual(ask("/count"), first)
        other = ask("/other")
        self.assertEqual((other[0][:3], other[1]), ("404", first[1] + 1))
        self.assertEqual(ask("/other"), other)
        self.assertEqual(ask("/count"), (first[0], other[1]))
        self.assertEqual(ask("/busy")[0][:3], "503")
        self.assertNotEqual(ask("/busy"), ask("/busy"))

    def test_adds_to_a_file_of_another_tool(self):
        file = self.path("other.har")
        for text, before in [("", 0), (json.dumps({"log": {"entries": [
                {"request": {"method": "GET", "url": "https://example.com/"}, "response": {"status": 200}}]}}, indent=2), 1)]:
            with open(file, "w") as f:
                f.write(text)
            self.launch("--record", file, "--replay", file)
            self.assertRegex(self.fetch(), "^200")
            skyroom("quit", "RepeatTest")
            with open(file) as f:
                self.assertEqual(len(json.load(f)["log"]["entries"]), before + 1)

    def test_idle_without_telemetry(self):
        route = "app.route('**/x', async route => { await sleep(4000); await route.abort(); })"
        fetch = "await app.getByRole('button', { name: 'Fetch' }).tap(); return await app.waitForIdle({ quiet: 200, timeout: 2000 })"
        for url, idle in [("https://api.example.com/x", "false"), ("https://firebaselogging-pa.googleapis.com/x", "true")]:
            self.assertEqual(skyroom("run", "--detach", "--headless", "--mute", APP, url).returncode, 0)
            self.assertEqual(self.eval(f"{route}; {fetch}"), idle, url)
            skyroom("quit", "RepeatTest")

    def test_routes(self):
        self.launch()
        self.eval("app.route('**/count', { status: 418, json: { tea: true } })")
        self.assertEqual(self.fetch(), '418 {"tea":true}')
        self.eval("app.route(/count/, route => route.abort('timedout'))")
        self.assertEqual(self.fetch(), "error -1001")
        self.eval("app.route('**', route => { throw new Error('oops') })")
        self.assertEqual(self.fetch(), "error -1")
        self.eval("app.unroute()")
        self.assertRegex(self.fetch(), r"^200 answer \d+$")

    def test_changed_answers(self):
        change = "app.route('**/moved', async route => { const response = await route.fetch(); " \
                 "await route.fulfill({ response, body: `${await response.text()} from ${response.url()}` }); })"
        file = self.path("changed.har")
        self.launch("--record", file, path="/moved")
        self.eval(change)
        changed = self.fetch()
        self.assertRegex(changed, rf"^200 answer \d+ from {self.url}/count$")
        self.assertEqual(self.eval("return app.network.requests('**').map(r => r.from).join()"), "route")
        self.eval("app.route('**', async route => { const response = await route.fetch({ method: 'POST', postData: { a: 1 }, headers: {} }); "
                  "const json = await response.json(); json.more = true; await route.fulfill({ response, json }); })")
        self.assertEqual(self.fetch(), '201 {"sent":"{\\"a\\":1}","type":"application/json","token":null,"more":true}')
        skyroom("quit", "RepeatTest")
        asked = Server.count
        self.launch("--replay", file, path="/moved")
        self.eval(change)
        self.assertEqual(self.fetch(), changed)
        self.eval("app.route('**/moved', route => route.fetch({ url: 'http://127.0.0.1/unknown' }))")
        self.assertEqual(self.fetch(), "error -1009")
        self.assertEqual(Server.count, asked)

    def test_conditions(self):
        self.launch("--network", "offline")
        self.assertEqual(self.fetch(), "error -1009")
        self.eval("app.network.setConditions({ latency: 1500 })")
        started = time.monotonic()
        self.assertRegex(self.fetch(), r"^200 answer")
        self.assertGreater(time.monotonic() - started, 1.5)
        self.eval("app.network.setConditions({ latency: 60000 }); app.route('**/count', async route => { "
                  "const response = await route.fetch(); app.network.setConditions(null); await route.fulfill({ response }); })")
        self.assertRegex(self.fetch(), r"^200 answer")

    def test_waiting_in_the_app_s_time(self):
        self.launch(*MANUAL)
        self.eval("app.route('**/count', async route => { await sleep(3000); await route.continue(); })")
        self.assertRegex(self.fetch(), r"^200 answer")
        self.eval("app.unroute(); app.network.setConditions({ latency: 3000 }); globalThis.before = app.clock.now()")
        self.assertRegex(self.fetch(), r"^200 answer")
        self.assertGreaterEqual(float(self.eval("return app.clock.now() - before")), 3000)

    def test_offline_without_urlsession(self):
        self.launch("--network", "offline")
        states = self.press("Connect", "connections", "await expect(app.getByTestId('connections')).toContainText('Network is down')")
        self.assertRegex(states, r"127.0.0.1: ready\s+192.0.2.1: waiting\(.*Network is down")
        self.eval("app.network.setConditions(null)")
        self.assertRegex(self.press("Connect", "connections", "await new Promise(done => setTimeout(done, 500))"), "192.0.2.1: preparing")


class State(RepeatTest):
    def remember(self, word):
        self.eval(f"await app.getByTestId('word').fill('{word}'); await app.getByRole('button', {{ name: 'Remember' }}).tap(); "
                  f"await expect(app.getByTestId('memory')).toHaveText('{self.memory(word)}')")

    def recalled(self):
        return self.eval("return app.getByTestId('memory').text()")

    @staticmethod
    def memory(word):
        return f"file {word}, group {word}, defaults {word}, group defaults {word}, keychain {word}"

    def tearDown(self):
        super().tearDown()
        for name in ["one", "two"]:
            skyroom("state", "delete", APP, name)

    def test_save_and_restore(self):
        self.launch("-p", "state")
        self.remember("one")
        self.assertEqual(skyroom_json("state", "save", "RepeatTest", "one")[0], 0)   # while it runs
        self.remember("two")
        skyroom("quit", "RepeatTest")
        self.assertEqual(skyroom_json("state", "save", "RepeatTest", "two")[1]["profile"], "state")
        for word in ["one", "two", "one"]:
            done = skyroom("state", "restore", "RepeatTest", word, "--relaunch")
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertEqual(self.recalled(), self.memory(word))
        names = [s["name"] for s in skyroom_json("state", "list", "dev.cyan.repeattest")[1]["states"]]
        self.assertLessEqual({"one", "two"}, set(names))

    def test_a_profile_has_its_own(self):
        for profile in ["default", "first", "second"]:
            self.launch("-p", profile)
            if profile != "default":
                self.addCleanup(skyroom, "profiles", "delete", APP, profile)
                self.assertEqual(self.recalled(), self.memory("-"))
            self.remember(profile)
            skyroom("quit", "RepeatTest")
        for profile in ["default", "first", "second"]:
            self.launch("-p", profile)
            self.assertEqual(self.recalled(), self.memory(profile))
            skyroom("quit", "RepeatTest")

    def test_from_profile_to_profile(self):
        def restore(state, profile):
            self.addCleanup(skyroom, "profiles", "delete", APP, profile)
            done = skyroom("state", "restore", APP, state, "-p", profile)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.launch("-p", profile)
            self.assertEqual(self.recalled(), self.memory(state))
        self.launch()
        self.remember("one")
        self.assertEqual(skyroom_json("state", "save", "RepeatTest", "one")[0], 0)
        skyroom("quit", "RepeatTest")
        restore("one", "other")
        self.remember("two")
        self.assertEqual(skyroom_json("state", "save", "RepeatTest", "two")[0], 0)
        skyroom("quit", "RepeatTest")
        restore("two", "default")
        self.remember("two")   # in the same files, not in new ones beside them
        skyroom("quit", "RepeatTest")
        restore("one", "default")
        skyroom("quit", "RepeatTest")
        with open(self.path("state.js"), "w") as f:
            f.write("({ a: async () => console.log(await app.getByTestId('memory').text()) })")
        done = skyroom("capture", "-p", "default", "-f", self.path("state.js"), "-o", self.path("captured"), APP, self.url)
        self.assertIn(self.memory("one"), done.stdout + done.stderr)

    def test_a_restore_that_fails_leaves_the_data(self):
        self.addCleanup(skyroom, "profiles", "delete", APP, "state")
        self.launch("-p", "state")
        self.remember("one")
        skyroom("quit", "RepeatTest")
        self.assertEqual(skyroom_json("state", "save", APP, "one", "-p", "state")[0], 0)
        self.launch("-p", "state")
        self.remember("two")
        skyroom("quit", "RepeatTest")
        saved = os.path.join(os.environ["SKYROOM_DATA"], "States/dev.cyan.repeattest/one")
        container, keychain = os.path.join(saved, "Container"), os.path.join(saved, "ios/Keychain.plist")
        groups = os.path.join(saved, "ios/Groups")

        def fails(what):
            status, reply = skyroom_json("state", "restore", APP, "one", "-p", "state")
            self.assertEqual((status, reply.get("error", {}).get("code")), (1, "failed"), what)
            self.launch("-p", "state")
            self.assertEqual(self.recalled(), self.memory("two"), what)
            skyroom("quit", "RepeatTest")
        for closed in container, os.path.join(groups, os.listdir(groups)[0]):
            inside = os.path.join(closed, "closed")
            os.mkdir(inside, 0)
            fails(inside)
            os.rmdir(inside)
        for gone in container, keychain:
            os.rename(gone, gone + ".away")
            if gone == keychain:
                with open(keychain, "w") as f:
                    f.write("damaged")
            fails(gone)
            os.rename(gone + ".away", gone)
        done = skyroom("state", "restore", APP, "one", "-p", "state", "--relaunch")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.recalled(), self.memory("one"))

    def test_failures(self):
        for status, code, *args in [(1, "no_such_state", "restore", APP, "nowhere"), (4, "no_such_app", "save", "dev.cyan.nothing", "x"),
                                    (2, "usage", "save", APP, "../x"), (2, "usage", "rename", APP, "x"),
                                    (2, "usage", "import", APP, "x"), (1, "failed", "import", APP, "x", "no-such-simulator"),
                                    (4, "no_such_app", "import", "../dev.cyan.nothing", "x", "booted")]:
            got, reply = skyroom_json("state", *args)
            self.assertEqual((got, reply["error"]["code"]), (status, code), reply)


class Touches(unittest.TestCase):
    APP = os.path.join(ROOT, "build", "apps", "Overlays.app")

    def tearDown(self):
        skyroom("quit", "Overlays")

    def test_tap_stops_a_moving_list(self):
        def scrolled(after):
            skyroom("run", "--detach", "--headless", "--mute", *MANUAL, self.APP)
            done = skyroom("eval", "Overlays", f"await app.swipe(200, 500, 200, 350, {{ duration: 100, settle: false }}); {after}; await app.waitForIdle(); "
                                              "let list = objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'hitTest:withEvent:', { x: 200, y: 400 }, null); "
                                              "while (!objc.send(list, 'isKindOfClass:', objc.class('UIScrollView'))) { list = objc.send(list, 'superview') } "
                                              "return objc.send(list, 'contentOffset').y")
            self.assertEqual(done.returncode, 0, done.stderr)
            skyroom("quit", "Overlays")
            return float(done.stdout)
        caught = "await sleep(50); await app.tap(200, 400)"
        stopped = scrolled(caught)
        self.assertLess(stopped, scrolled("") - 5)
        self.assertEqual(scrolled(caught), stopped)


class Options(unittest.TestCase):
    def test_wrong_values(self):
        for option, value in [("--clock", "0"), ("--clock", "fast"), ("--date", "tomorrow"), ("--time-zone", "Mars/Base"), ("--seed", "-1"),
                              ("--replay", "/nowhere.har"), ("--record", "/nowhere/x.har"), ("--network", "latency=x"), ("--clock", "leap")]:
            status, reply = skyroom_json("run", "--detach", "--headless", option, value, APP)
            self.assertEqual((status, reply["error"]["code"]), (2, "usage"), reply)
            self.assertIn(option, reply["error"]["message"])
        status, reply = skyroom_json("run", "--detach", "--record", "/tmp/a.har", "--replay", "/tmp/b.har", APP)
        self.assertEqual((status, reply["error"]["code"]), (2, "usage"), reply)


if __name__ == "__main__":
    unittest.main()
