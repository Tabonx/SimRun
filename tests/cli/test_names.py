"""Which app and which run a name means."""
import os
import shutil
import subprocess
import tempfile
import time
import unittest

from skyroom import FAIL_TEST, launch, skyroom, skyroom_json


class Names(unittest.TestCase):
    """an app is known by the same names to every command, also once it has ended"""

    def setUp(self):
        self.directory = tempfile.mkdtemp(prefix="skyroom-names-", dir="/tmp")
        self.addCleanup(shutil.rmtree, self.directory)
        self.first = self.copy("one")

    def copy(self, name):
        app = os.path.join(self.directory, name, "Named.app")
        shutil.copytree(FAIL_TEST, app)
        info = os.path.join(app, "Info.plist")
        subprocess.run(["plutil", "-replace", "CFBundleIdentifier", "-string", f"com.tabonx.skyroom.named.{name}", info], check=True)
        subprocess.run(["plutil", "-replace", "CFBundleDisplayName", "-string", "Named", info], check=True)
        subprocess.run(["codesign", "-s", "-", "-f", app], check=True, capture_output=True)
        self.addCleanup(skyroom, "profiles", "delete", f"com.tabonx.skyroom.named.{name}", "mine")
        return app

    def run_once(self, app):
        status, reply = launch("-p", "mine", app)
        self.assertEqual(status, 0, reply)
        self.assertEqual(skyroom("quit", "Named").returncode, 0)

    def profiles(self, name):
        status, reply = skyroom_json("profiles", name)
        self.assertEqual(status, 0, reply)
        self.assertTrue(all(app["profiles"] == sorted(app["lastUsed"]) for app in reply["apps"]), reply)
        return [{"id": app["id"], "profiles": app["profiles"]} for app in reply["apps"]]

    def test_a_folder_called_like_the_app(self):
        self.run_once(self.first)
        os.mkdir(os.path.join(self.directory, "named"))
        done = skyroom("profiles", "delete", "Named", "mine", cwd=self.directory)
        self.assertEqual((done.returncode, done.stdout), (0, "deleted mine\n"), done.stderr)

    def test_after_skyroom_has_ended(self):
        self.run_once(self.first)
        skyroom("stop")
        for name in ("Named", "named", "com.tabonx.skyroom.named.one", self.first):
            self.assertEqual(self.profiles(name), [{"id": "com.tabonx.skyroom.named.one", "profiles": ["mine"]}])
        self.assertIn("No app \"Nobody\"", skyroom("profiles", "Nobody").stderr)

    def test_a_bundle_that_has_been_deleted(self):
        self.run_once(self.first)
        shutil.rmtree(self.first)
        self.assertEqual(self.profiles("Named"), [{"id": "com.tabonx.skyroom.named.one", "profiles": ["mine"]}])
        skyroom("stop")
        self.assertEqual(self.profiles("Named"), [{"id": "com.tabonx.skyroom.named.one", "profiles": ["mine"]}])

    def test_one_name_of_two_apps(self):
        self.run_once(self.first)
        self.run_once(self.copy("two"))
        skyroom("stop")
        done = skyroom("profiles", "delete", "Named", "mine")
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("com.tabonx.skyroom.named.one, com.tabonx.skyroom.named.two", done.stderr)

    def test_one_name_of_two_apps_that_ran(self):
        second = self.copy("two")
        for restarted in (False, True):
            self.run_once(self.first)
            if restarted:
                skyroom("stop")
            self.run_once(second)
            for command in (["profiles", "delete", "Named", "mine"], ["state", "save", "Named", "-p", "mine", "kept"]):
                with self.subTest(command[0], restarted=restarted):
                    status, reply = skyroom_json(*command)
                    self.assertEqual((status, reply.get("error", {}).get("code")), (4, "ambiguous_app"), reply)
                    for name in "one", "two":
                        self.assertEqual(self.profiles(f"com.tabonx.skyroom.named.{name}")[0]["profiles"], ["mine"])
        launch("-p", "mine", second)
        status, reply = skyroom_json("state", "save", "Named", "kept")
        self.addCleanup(skyroom, "state", "delete", "com.tabonx.skyroom.named.two", "kept")
        skyroom("quit", "Named")
        self.assertEqual((status, reply.get("id")), (0, "com.tabonx.skyroom.named.two"), reply)

    def test_a_relative_path(self):
        self.assertEqual(launch("-p", "mine", self.first)[0], 0)
        self.addCleanup(skyroom, "quit", "com.tabonx.skyroom.named.one")
        for command in "inspect", "quit":
            self.assertEqual(skyroom(command, "one/Named.app", cwd=self.directory).returncode, 0, command)


class WhichRun(unittest.TestCase):
    def tearDown(self):
        for app in skyroom_json("list")[1]["apps"]:
            skyroom("quit", str(app["pid"]))

    def test_a_name_of_two_runs_never_means_one_that_has_ended(self):
        launch("-p", "ended", FAIL_TEST)
        skyroom("quit", "FailTest")
        live = {launch("-p", profile, FAIL_TEST)[1]["pid"] for profile in ("one", "two")}
        for command in (["logs", "FailTest"], ["relaunch", "FailTest"], ["openurl", "FailTest", "failtest://x"], ["notifications", "FailTest", "tap"]):
            with self.subTest(command[0]):
                status, reply = skyroom_json(*command)
                self.assertEqual((status, reply.get("error", {}).get("code")), (4, "ambiguous_app"), reply)
        self.assertEqual({app["pid"] for app in skyroom_json("list")[1]["apps"]}, live)
        self.assertEqual(skyroom_json("logs", "FailTest", "-p", "ended")[1]["exit"]["reason"], "was quit")

    def test_an_ended_run_does_not_show_the_log_of_the_next(self):
        pid = launch(FAIL_TEST, "later")[1]["pid"]
        while str(pid) in skyroom("list").stdout:
            time.sleep(0.1)
        newer = launch(FAIL_TEST)[1]["pid"]
        for ended in (False, True):
            with self.subTest(newer_has_ended=ended):
                status, reply = skyroom_json("logs", str(pid))
                self.assertEqual((status, reply.get("error", {}).get("code")), (1, "no_log"), reply)
                self.assertEqual(reply["error"]["exit"]["signal"], "SIGABRT")
                self.assertIn("FailTest: later", skyroom("crash", str(pid)).stdout)
                self.assertFalse({"log", "logTail"} & set(skyroom_json("eval", str(pid), "1")[1]["error"]))
                lines = skyroom_json("logs", str(newer))[1]["lines"]
                self.assertEqual([line for line in lines if line.startswith("FailTest: ")], ["FailTest: "], lines)
            skyroom("quit", str(newer))
