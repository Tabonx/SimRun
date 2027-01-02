"""`skyroom run`: launching, its limits, and what becomes of an app whose client goes away."""
import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest import mock

from skyroom import FAIL_TEST, SANDBOX, alive, block, hanging, launch, new_folder, running, skyroom, skyroom_json


class Launching(unittest.TestCase):
    def tearDown(self):
        skyroom("quit", "FailTest")

    def test_refused_script_preserves_previous_video(self):
        with mock.patch.dict(os.environ, SCRIPT_DISABLE="1"):
            self.assertEqual(launch(FAIL_TEST)[0], 0)
        with tempfile.TemporaryDirectory() as folder:
            video = os.path.join(folder, "previous.mp4")
            with open(video, "wb") as file:
                file.write(b"previous")
            done = skyroom("eval", "FailTest", "--video", video, "1")
            self.assertIn("SCRIPT_DISABLE", done.stderr)
            self.assertNotEqual(done.returncode, 0)
            skyroom("quit", "FailTest")
            self.assertEqual(launch(FAIL_TEST)[0], 0)
            with open(video, "rb") as file:
                self.assertEqual(file.read(), b"previous")
            self.assertEqual(skyroom("eval", "FailTest", "--video", video, "1").returncode, 0)
            self.assertGreater(os.path.getsize(video), len(b"previous"))

    def failure(self, code, status, *args):
        got, reply = launch(*args)
        self.assertEqual((reply["error"]["code"], got), (code, status), reply)
        self.assertNotIn("FailTest", running())
        return reply["error"]

    def test_keeps_to_its_limits_when_the_app_hangs(self):
        launch(FAIL_TEST)
        script = block("FailTest", 30)
        self.addCleanup(script.wait)
        start = time.time()
        status, reply = skyroom_json("eval", "FailTest", "--timeout", "1", "--snapshot", "1")
        self.assertEqual((status, reply["error"]["code"]), (5, "timeout"), reply)
        self.assertIn("FailTest hangs", reply["error"]["message"])
        self.assertLess(time.time() - start, 4)
        start = time.time()
        done = skyroom("quit", "FailTest")
        self.assertLess(time.time() - start, 4)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("FailTest hangs", done.stderr)
        self.assertNotIn("FailTest", running())

    def test_quits_in_order_from_a_run_loop_inside_a_block_of_the_main_queue(self):
        launch(FAIL_TEST)
        later = "objc.send('NSDate', 'dateWithTimeIntervalSinceNow:', 30)"
        script = block("FailTest", 30, f"objc.send(objc.send('NSRunLoop', 'mainRunLoop'), 'runUntilDate:', {later})")
        self.addCleanup(script.wait)
        done = skyroom("quit", "FailTest")
        self.assertEqual((done.returncode, done.stderr), (0, ""))
        self.assertNotIn("FailTest", running())

    def test_usable_and_outlives_the_client(self):
        status, app = launch(FAIL_TEST)
        self.assertEqual(status, 0, app)
        self.assertEqual(skyroom("eval", str(app["pid"]), "app.getByText('Still here').isVisible()").stdout, "true\n")
        self.assertEqual(skyroom_json("list")[1]["apps"][0]["profile"], "default")

    def test_runs_in_the_root_folder_as_on_ios(self):
        _, app = launch(FAIL_TEST)
        script = 'objc.send(objc.send("NSFileManager", "defaultManager"), "currentDirectoryPath")'
        self.assertEqual(skyroom("eval", str(app["pid"]), script).stdout, "/\n")

    def test_exits(self):
        error = self.failure("app_exited", 6, FAIL_TEST, "exit", "3")
        self.assertEqual(error["exit"]["status"], 3)
        self.assertIn("FailTest: exit", error["logTail"])

    def test_crashes(self):
        error = self.failure("app_exited", 6, FAIL_TEST, "abort")
        self.assertEqual(error["exit"]["signal"], "SIGABRT")
        self.assertIn(" main + ", "\n".join(error["exit"]["backtrace"]))

    def test_throws(self):
        error = self.failure("app_exited", 6, FAIL_TEST, "exception")
        self.assertIn("uncaught exception", "\n".join(error["logTail"]))

    def test_crashes_while_waited_for(self):
        self.failure("app_exited", 6, "--wait-for", "never", FAIL_TEST, "later")

    def test_says_which_setting_is_wrong(self):
        error = self.failure("launch_failed", 7, "--set", "content-size=large", FAIL_TEST)
        self.assertRegex(error["message"], "no setting content-size; there are .*text-size")

    def test_logs_nothing_but_what_the_app_writes(self):
        launch(FAIL_TEST)
        self.assertEqual(skyroom("logs", "FailTest").stdout, "FailTest: \n")

    def test_logs_tell_what_they_leave_out(self):
        launch(FAIL_TEST)
        reply = skyroom_json("logs", "FailTest")[1]
        self.assertNotIn("before", reply)
        lines = reply["lines"] + [f"{i} žluťoučký kůň " + "x" * 80 for i in range(20000)]
        with open(reply["log"], "a") as log:
            log.writelines(line + "\n" for line in lines[1:])
        done = skyroom("logs", "FailTest")
        self.assertEqual(done.stdout.splitlines(), lines[-100:])
        self.assertEqual(done.stderr, "skyroom: earlier lines left out: 19901, -n 20001 shows all\n")
        self.assertEqual(skyroom_json("logs", "FailTest", "-n", "0")[1]["before"], 20001)
        done = skyroom("logs", "FailTest", "-n", "20001")
        self.assertEqual((done.stdout.splitlines(), done.stderr), (lines, ""))

    def test_refuses_its_long_options_after_the_app(self):
        for command in ["run", "--detach", "--headless", "--mute"], ["capture", "-o", os.path.join(new_folder("refused"), "pictures")]:
            for late in ["--headless"], ["exit", "--detach"], ["--set=appearance=dark"], ["-p", "--", "--mute"], ["--help"]:
                with self.subTest(command=command[0], late=late):
                    done = skyroom(*command, FAIL_TEST, *late)
                    self.assertEqual((done.returncode, done.stdout), (2, ""), done.stderr)
                    self.assertRegex(done.stderr, "^skyroom: --")
                    self.assertIn(f"is an option of skyroom {command[0]}, which goes before the app. To give it to the app: FailTest.app -- {late[-1]}\n", done.stderr)
        self.assertEqual(json.loads(skyroom("run", "--headless", "--mute", FAIL_TEST, "--detach", "--json").stdout)["error"]["code"], "usage")
        self.assertNotIn("FailTest", running())

    def test_gives_the_app_what_is_its_own(self):
        def given(*args):
            self.assertEqual(launch(FAIL_TEST, *args)[0], 0)
            done = skyroom("eval", "FailTest", "return objc.send(objc.send('NSProcessInfo', 'processInfo'), 'arguments').slice(1).join(' ')")
            skyroom("quit", "FailTest")
            return done.stdout.strip()
        self.assertEqual(given("--", "--detach", "--", "-p", "--json"), "--detach -- -p --json")
        self.assertEqual(given("-x", "--unknown", "--unknown=1", "-p", "other"), "-x --unknown --unknown=1 -p other")
        self.assertIn("-p comes after the app", skyroom("run", "--detach", "--headless", "--mute", FAIL_TEST, "-p", "other").stderr)

    def test_never_draws(self):
        self.failure("timeout", 5, "--timeout", "2", FAIL_TEST, "blank")

    def test_no_such_app(self):
        self.failure("launch_failed", 7, "nowhere.app")

    def test_an_app_without_a_screen(self):
        for key, value in ("LSApplicationLaunchProhibited", "true"), ("SBAppTags", '["hidden"]'), ("SBRepresentedBundleIdentifier", '"dev.other"'):
            with self.subTest(key):
                app = shutil.copytree(FAIL_TEST, os.path.join(new_folder("screenless"), "Stickers.app"))
                subprocess.run(["plutil", "-insert", key, "-json", value, os.path.join(app, "Info.plist")], check=True)
                self.assertIn("has no screen of its own", self.failure("launch_failed", 7, app)["message"])

    def test_waited_for_in_vain(self):
        status, reply = launch("--wait-for", "never", "--timeout", "4", FAIL_TEST)
        self.assertEqual((status, reply["error"]["code"]), (5, "timeout"), reply)
        self.assertEqual(reply["error"]["app"]["name"], "FailTest")
        self.assertIn("FailTest", running())

    def test_already_running_and_relaunch(self):
        pid = launch(FAIL_TEST)[1]["pid"]
        status, reply = launch(FAIL_TEST)
        self.assertEqual((status, reply["error"]["code"]), (7, "already_running"))
        status, app = skyroom_json("relaunch", "FailTest", "--wait-for", "Still here")
        self.assertEqual(status, 0, app)
        self.assertNotEqual(app["pid"], pid)

    def test_a_copy_of_the_app_shares_its_data(self):
        launch(FAIL_TEST)
        status, reply = launch(shutil.copytree(FAIL_TEST, os.path.join(new_folder("copy"), "Copy.app")))
        self.addCleanup(skyroom, "quit", str(reply.get("pid")))
        self.assertEqual(status, 7, reply)
        self.assertIn(FAIL_TEST, reply["error"]["message"])

    def test_ends_with_the_process_it_runs_for(self):
        script = subprocess.Popen(["sleep", "600"])
        self.addCleanup(script.kill)
        launch("--while", str(script.pid), FAIL_TEST)
        self.assertEqual(skyroom_json("relaunch", "FailTest")[0], 0)
        self.assertIn("FailTest", running())
        script.kill()
        script.wait()
        status, reply = skyroom_json("eval", "FailTest", "await new Promise(() => {})")
        self.assertEqual(status, 6, reply)
        self.assertIn(f"process {script.pid}, which it ran for, has ended", reply["error"]["message"])
        self.assertEqual(launch("--while", str(script.pid), FAIL_TEST)[0], 2)

    def test_client_goes_away(self):
        client = subprocess.Popen([SANDBOX, "run", "--detach", "--headless", "--wait-for", "never", FAIL_TEST])
        while "FailTest" not in running():
            time.sleep(0.1)
        self.assertEqual(skyroom("eval", "FailTest", "1 + 1").stdout, "2\n")   # now the client waits for its UI
        client.kill()
        client.wait()
        for _ in range(100):
            if "FailTest" not in running():
                return
            time.sleep(0.1)
        self.fail("it is still running")

    def test_client_goes_away_while_the_app_before_quits(self):
        for command in (["relaunch", "FailTest"], ["run", "--detach", "--headless", "--mute", FAIL_TEST]):
            with self.subTest(command[0]):
                pid = launch(FAIL_TEST)[1]["pid"]
                with hanging(pid):
                    self.addCleanup(subprocess.Popen([SANDBOX, "quit", "FailTest"]).wait)
                    time.sleep(0.3)
                    client = subprocess.Popen([SANDBOX, *command])
                    time.sleep(0.3)
                    client.kill()
                    client.wait()
                    self.assertEqual(running(), ["FailTest"])
                while alive(pid):
                    time.sleep(0.05)
                status, reply = launch(FAIL_TEST)
                self.assertEqual(status, 0, reply)
                skyroom("quit", "FailTest")

    def test_in_the_foreground(self):
        self.assertEqual(skyroom("run", "--headless", "--mute", FAIL_TEST, "exit", "3").returncode, 3)
