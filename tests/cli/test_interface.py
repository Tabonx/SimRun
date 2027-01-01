"""What SkyRoom's interface asks of the server."""
import contextlib
import fcntl
import glob
import os
import plistlib
import shutil
import socket
import stat
import struct
import subprocess
import tempfile
import time
import unittest

from skyroom import SANDBOX, SUI, hanging, launch, running, skyroom, skyroom_json


class Interface(unittest.TestCase):
    """what a person's click in the interface asks of the server"""

    def setUp(self):
        skyroom("runtimes")   # starts it
        lines = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout.splitlines()
        self.environment = dict(line.removeprefix("export ").split("=", 1) for line in lines)
        self.addCleanup(skyroom, "profiles", "delete", "dev.cyan.sui", "clicked")
        self.addCleanup(skyroom, "quit", "SUI")

    def send(self, **request):
        connection = socket.socket(socket.AF_UNIX)
        connection.connect(self.environment["SKYROOMD_SOCKET"])
        data = plistlib.dumps(request, fmt=plistlib.FMT_BINARY)
        connection.sendall(struct.pack("=I", len(data)) + data)
        return connection

    def answer(self, connection):
        with connection, connection.makefile("rb") as answer:
            return plistlib.loads(answer.read(struct.unpack("=I", answer.read(4))[0]))

    def ask(self, **request):
        return self.answer(self.send(**request))

    def run_app(self, ask=None, **more):
        return (ask or self.ask)(**{**dict(action="run", detach=True, headless=True, owner="SkyRoom", argv=[SUI], env=[], variables={"AUDIO_MUTE": "1"}, profile="clicked"), **more})

    def defaults(self, script):
        return skyroom("eval", "SUI", f"const d = objc.send('NSUserDefaults', 'standardUserDefaults'); {script}").stdout

    def test_an_owner_behind_a_wrapper(self):
        launching = [SANDBOX, "run", "--detach", "--headless", "--mute", "-p", "clicked", SUI]
        owners = []
        for wrapper in [], ["/usr/bin/lockf", "-k", self.environment["SKYROOMD_SOCKET"] + ".wrapper"]:
            subprocess.run(wrapper + launching, check=True, capture_output=True)
            owners.append(self.ask(action="list")["instances"][0]["owner"])
            skyroom("quit", "SUI")
        self.assertEqual(owners[0], owners[1])

    def test_a_run_replaces_another(self):
        first = self.run_app()
        self.assertEqual(self.run_app()["code"], "already_running")
        second = self.run_app(replaces=first["launchID"])
        self.assertNotIn("error", second)
        self.assertEqual([app["launchID"] for app in self.ask(action="list")["instances"]], [second["launchID"]])
        third = self.ask(action="relaunch", instance=second["launchID"], owner="SkyRoom")   # not the first one again
        self.assertNotIn("error", third)
        skyroom("quit", "SUI")
        self.assertNotIn("error", self.run_app(replaces=third["launchID"]))

    def test_the_app_starts_also_when_the_interface_goes_away(self):
        self.run_app()
        for asked in {"replaces": True}, {"replaces": True, "data": {}}:
            with self.subTest(asked):
                [before] = self.ask(action="list")["instances"]
                self.run_app(self.send, **{**asked, "replaces": before["launchID"]}).close()
                for _ in range(200):
                    apps = [app["launchID"] for app in self.ask(action="list")["instances"]]
                    if apps and apps != [before["launchID"]]:
                        break
                    time.sleep(0.1)
                self.assertEqual(skyroom("eval", "SUI", "1 + 1").stdout, "2\n")

    def test_the_app_goes_on_when_the_interface_goes_away_while_it_waits_for_its_ui(self):
        waiting = self.run_app(self.send, waitFor="app.getByText('never')")
        while not self.ask(action="list")["instances"]:
            time.sleep(0.1)
        self.assertEqual(skyroom("eval", "SUI", "1 + 1").stdout, "2\n")   # now it waits for its UI
        waiting.close()
        self.assertEqual(skyroom("eval", "SUI", "await new Promise(done => setTimeout(done, 1000)); return 2").stdout, "2\n")

    def test_a_profile_that_cannot_be_deleted(self):
        delete = dict(action="profiles", app="dev.cyan.sui", delete=["clicked"])
        self.run_app()
        refused = self.ask(**delete)
        self.assertEqual(refused["deleted"], [])
        self.assertIn("running in clicked", refused.get("error", ""))
        skyroom("quit", "SUI")
        profile = f"{self.environment['SKYROOM_DATA']}/Containers/Data/Profiles/dev.cyan.sui/clicked"
        os.chflags(profile, stat.UF_IMMUTABLE)
        self.addCleanup(lambda: os.path.exists(profile) and os.chflags(profile, 0))
        refused = self.ask(**delete)
        self.assertEqual(refused["deleted"], [])
        self.assertIn("in profile clicked: Operation not permitted", refused.get("error", ""))
        os.chflags(profile, 0)
        self.assertEqual(self.ask(**delete), {"id": "dev.cyan.sui", "deleted": ["clicked"]})

    def test_starts_without_data(self):
        self.run_app()
        self.defaults("objc.send(d, 'setObject:forKey:', 'old', 'probe')")
        self.assertNotIn("error", self.run_app(data={}))
        self.assertEqual(len(running()), 1)
        self.assertEqual(self.defaults("return String(objc.send(d, 'stringForKey:', 'probe'))"), "null\n")

    def test_new_data_ends_only_the_runs_that_may_end(self):
        run = self.run_app()["launchID"]
        self.keep("old")
        for ends in [], ["another"]:
            self.assertEqual(self.run_app(data={"ends": ends})["code"], "already_running")
        self.assertEqual(self.run_app(data={"ends": run})["code"], "usage")
        self.assertEqual([app["launchID"] for app in self.ask(action="list")["instances"]], [run])
        self.assertEqual(self.kept(), "old")
        self.assertNotIn("error", self.run_app(data={"ends": [run]}))
        self.assertEqual(self.kept(), "null")

    def test_nothing_is_lost_for_a_run_that_cannot_start(self):
        before = self.run_app()
        self.defaults("objc.send(d, 'setObject:forKey:', 'old', 'probe')")
        for asked in {"device": "iPhone 1", "data": {}}, {"device": "iPhone 1"}, {"runtime": "1.0", "data": {}}, {"data": {"state": "deleted"}}:
            with self.subTest(asked):
                refused = self.run_app(replaces=before["launchID"], **asked)
                self.assertEqual((refused["code"], "shown" in refused), ("launch_failed", False))
                self.assertEqual([app["launchID"] for app in self.ask(action="list")["instances"]], [before["launchID"]])
                self.assertEqual(self.defaults("return objc.send(d, 'stringForKey:', 'probe')"), "old\n")

    def saved(self, name):
        """a run whose data is saved as `name` and has changed since"""
        run = self.run_app()
        self.keep("saved")
        self.assertEqual(skyroom("state", "save", "SUI", name).returncode, 0)
        self.addCleanup(skyroom, "state", "delete", "dev.cyan.sui", name)
        self.keep("changed")
        return run

    def keep(self, value):
        self.defaults(f"objc.send(d, 'setObject:forKey:', '{value}', 'probe')")

    def kept(self):
        return self.defaults("return String(objc.send(d, 'stringForKey:', 'probe'))").strip()

    def hanging(self):
        [run] = self.ask(action="list")["instances"]
        return hanging(run["pid"])

    def wait_until_replaced(self):
        """until SkyRoom has asked the app to quit for the sake of its data"""
        for _ in range(100):
            refused = self.run_app()
            self.assertEqual(refused.get("code"), "already_running")
            if "is being replaced" in refused["error"]:
                return
            time.sleep(0.02)
        self.fail(refused["error"])

    def test_a_profile_is_held_until_the_run_with_other_data_has_started(self):
        self.saved("held")
        for data, has in ({}, "null"), ({"state": "held"}, "saved"):
            with self.subTest(data):
                with self.hanging():
                    first = self.run_app(self.send, data=data)
                    self.wait_until_replaced()
                    self.assertEqual(self.run_app(data={})["code"], "already_running")
                    self.assertIn("is being replaced", skyroom("run", "--headless", "--mute", "-p", "clicked", SUI).stderr)
                    self.assertEqual(skyroom_json("state", "restore", "dev.cyan.sui", "held", "-p", "clicked")[1]["error"]["code"], "failed")
                    self.assertEqual(skyroom("profiles", "delete", "dev.cyan.sui", "clicked").returncode, 1)
                app = self.answer(first)
                self.assertNotIn("error", app)
                self.assertEqual([run["launchID"] for run in self.ask(action="list")["instances"]], [app["launchID"]])
                self.assertEqual(self.kept(), has)
                self.assertTrue(os.path.isdir(os.path.join(self.environment["SKYROOM_DATA"], "Containers/Data/Profiles/dev.cyan.sui/clicked/Documents")))
                self.keep("changed")

    def test_restore_by_path_uses_the_running_profile(self):
        self.saved("by-path")
        status, reply = skyroom_json("state", "restore", SUI, "by-path")
        self.assertEqual((status, reply.get("profile")), (0, "clicked"), reply)
        self.assertNotIn("error", self.run_app())
        self.assertEqual(self.kept(), "saved")
        self.assertEqual(launch("-p", "other", SUI)[0], 0)
        self.addCleanup(skyroom, "profiles", "delete", SUI, "other")
        self.addCleanup(skyroom, "quit", SUI, "-p", "other")
        status, reply = skyroom_json("state", "restore", SUI, "by-path")
        self.assertEqual(status, 4, reply)
        self.assertEqual(reply["error"]["code"], "ambiguous_app")

    def test_a_profile_is_held_until_a_state_is_restored(self):
        self.saved("held")
        with self.hanging():
            restore = self.send(action="state", do="restore", app="dev.cyan.sui", name="held", profile="clicked")
            self.wait_until_replaced()
        self.assertEqual(self.answer(restore)["name"], "held")
        self.assertEqual(skyroom_json("state", "restore", "nowhere", "held", "-p", "clicked")[1]["error"]["code"], "no_such_app")
        self.assertNotIn("error", self.run_app())
        self.assertEqual(self.kept(), "saved")

    def test_the_data_stays_if_the_run_is_given_up_or_its_state_goes(self):
        self.saved("given up")
        with self.hanging():
            client = self.run_app(self.send, data={}, owner="an agent")
            self.wait_until_replaced()
            client.close()
            self.ask(action="list")   # answered after the server has seen the client go
        self.assertNotIn("error", self.run_app())
        self.assertEqual(self.kept(), "changed")
        with self.hanging():
            client = self.run_app(self.send, data={"state": "given up"})
            self.wait_until_replaced()
            self.assertEqual(skyroom("state", "delete", "dev.cyan.sui", "given up").returncode, 0)
        self.assertEqual(self.answer(client)["code"], "launch_failed")
        self.assertNotIn("error", self.run_app())
        self.assertEqual(self.kept(), "changed")

    def test_a_build_that_cannot_be_copied_ends_nothing(self):
        with tempfile.TemporaryDirectory() as folder:
            app = shutil.copytree(SUI, os.path.join(folder, f"Device{os.getpid()}.app"))
            subprocess.run(["vtool", "-set-build-version", "ios", "17.0", "26.0", "-replace", "-output", os.path.join(app, "SUI"), os.path.join(SUI, "SUI")],
                           check=True, capture_output=True)
            os.makedirs(os.path.join(app, "Frameworks", "Empty.framework"))
            before = self.run_app()
            self.keep("old")
            for asked in {"data": {}}, {"replaces": before["launchID"]}:
                with self.subTest(asked):
                    self.assertIn("Couldn't make a copy", self.run_app(argv=[app], **asked)["error"])
                    self.assertEqual([run["launchID"] for run in self.ask(action="list")["instances"]], [before["launchID"]])
                    self.assertEqual(self.kept(), "old")
        for left in glob.glob(os.path.expanduser(f"~/Library/Caches/com.tabonx.*skyroom*/DeviceBuilds/Device{os.getpid()}-*")):
            os.rmdir(left)

    def test_a_profile_has_one_run_whatever_the_case_of_its_name(self):
        self.run_app()
        self.assertEqual(self.run_app(profile="Clicked")["code"], "already_running")
        skyroom("quit", "SUI")
        self.assertEqual(self.run_app(profile="Clicked")["profile"], "clicked")

    def test_a_state_replaces_the_groups_it_has_and_the_app_made(self):
        self.run_app()
        skyroom("quit", "SUI")
        self.assertEqual(skyroom("state", "save", "dev.cyan.sui", "groups", "-p", "clicked").returncode, 0)
        self.addCleanup(skyroom, "state", "delete", "dev.cyan.sui", "groups")
        data = self.environment["SKYROOM_DATA"]
        now, saved = os.path.join(data, "Containers/Shared/AppGroup"), os.path.join(data, "States/dev.cyan.sui/groups/iOS/Groups")

        def group(folder, name, creator, content):
            path = os.path.join(folder, name)
            os.makedirs(path)
            self.addCleanup(shutil.rmtree, path, True)
            with open(os.path.join(path, ".com.apple.mobile_container_manager.metadata.plist"), "wb") as file:
                plistlib.dump({"MCMMetadataIdentifier": name, "MCMMetadataCreator": creator}, file)
            with open(os.path.join(path, content), "w", encoding="utf-8"):
                return path
        shared, own, other = [group(now, name, creator, "old") for name, creator in
                              [("group.shared", "dev.other"), ("group.own", "dev.cyan.sui"), ("group.other", "dev.other")]]
        group(saved, "group.shared", "dev.cyan.sui", "new")
        done = skyroom("state", "restore", "dev.cyan.sui", "groups", "-p", "default")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([[name for name in os.listdir(path) if name[0] != "."] for path in (shared, own, other)], [["new"], [], ["old"]])

    def test_save_with_a_busy_keychain(self):
        self.saved("busy")
        shared = os.path.join(self.environment["SKYROOM_DATA"], "Containers/Data/Profiles/dev.cyan.sui/clicked/Library/SkyRoom/Shared/iOS")
        with open(os.path.join(shared, "Library/Keychains/skyroom-keychain.plist.lock"), "r+") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            done = subprocess.run([SANDBOX, "state", "save", "SUI", "busy"], capture_output=True, text=True, timeout=3)
            self.assertNotEqual(done.returncode, 0)
            self.assertIn("busy", done.stderr)
        self.assertEqual(self.kept(), "changed")
        self.assertEqual(skyroom("state", "restore", "SUI", "busy").returncode, 0)
        self.assertNotIn("error", self.run_app())
        self.assertEqual(self.kept(), "saved")
        self.assertEqual(skyroom("state", "save", "SUI", "busy").returncode, 0)

    def test_a_keychain_file_that_cannot_be_read_keeps_the_data(self):
        self.saved("whole")
        data = self.environment["SKYROOM_DATA"]
        note, keychain = os.path.join(data, "Containers/Data/Application/dev.cyan.sui/Documents/note"), os.path.join(data, "Library/Keychains/skyroom-keychain.plist")
        for path in note, keychain:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            self.addCleanup(os.remove, path)
            with open(path, "w", encoding="utf-8") as file:
                file.write("no list")
        self.assertIn("keychain", skyroom("state", "restore", "dev.cyan.sui", "whole", "-p", "default").stderr)
        self.assertTrue(os.path.exists(note))
        with open(os.path.join(data, "States/dev.cyan.sui/whole/iOS/Keychain.plist"), "wb") as file:
            plistlib.dump([{"class": "genp", "creator": "dev.cyan.sui"}], file)
        with open(keychain, "wb") as file:
            plistlib.dump({"version": 1, "items": [{"class": "genp", "creator": "dev.other"}]}, file)
        os.chmod(keychain, 0)
        self.assertIn("keychain", skyroom("state", "restore", "dev.cyan.sui", "whole", "-p", "default").stderr)
        self.assertTrue(os.path.exists(note))
        os.chmod(keychain, 0o600)
        with open(keychain, "rb") as file:
            self.assertEqual([item["creator"] for item in plistlib.load(file)["items"]], ["dev.other"])

    def test_notes_the_build(self):
        started = self.run_app()["started"].replace(microsecond=0)
        file = os.path.join(os.path.dirname(self.environment["SKYROOMD_LOG"]), "builds", "dev.cyan.sui.plist")
        for _ in range(100):
            with contextlib.suppress(FileNotFoundError), open(file, "rb") as builds:
                if {os.path.realpath(path): ran for path, ran in plistlib.load(builds).items()}.get(os.path.realpath(SUI)) == started:
                    return
            time.sleep(0.1)
        self.fail(f"{file} doesn't have the launch at {started}")
