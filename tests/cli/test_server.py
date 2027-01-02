"""The server: when it starts, gives way to another version, and ends."""
import fcntl
import json
import os
import plistlib
import re
import shutil
import signal
import socket
import subprocess
import time
import unittest

from skyroom import ROOT, SANDBOX, SUI, answer, new_folder, skyroom, skyroom_json


class Server(unittest.TestCase):
    def test_gives_way_to_another_version_once_nothing_runs_in_it(self):
        self.gives_way()

    def test_gives_way_to_what_replaced_it(self):
        app, environment = self.copy()
        tool = os.path.join(app, "Contents", "Helpers", "skyroom")
        def call(*args):
            return answer([tool, *args], env=environment)
        def server():
            return json.loads(call("status", "--json").stdout)["pid"]
        self.addCleanup(call, "stop")
        self.assertEqual(call("run", "--detach", "--headless", "--mute", SUI).returncode, 0)
        before = server()
        subprocess.run(["ditto", app, app + ".new"], check=True)
        shutil.rmtree(app)
        os.rename(app + ".new", app)
        done = call("eval", "SUI", "1 + 1")
        self.assertEqual(done.stdout, "2\n")
        self.assertRegex(done.stderr, r"^skyroom: SkyRoom was replaced while it ran.* until these have quit: SUI \(pid \d+, profile default\)\n$")
        self.assertEqual(server(), before)
        refused = call("run", "--json", "--detach", "--headless", "--mute", "-p", "late", SUI)
        self.assertEqual(refused.returncode, 1)
        self.assertRegex(json.loads(refused.stdout)["error"]["message"], r"run would use the old one until these have quit: SUI \(pid \d+, profile default\)\.")
        self.assertEqual(json.loads(call("status", "--json").stdout)["appCount"], 1)
        call("quit", "SUI")
        self.assertEqual(call("runtimes").stderr, "")
        self.assertNotEqual(server(), before)

    def test_runs_on_the_runtime_each_command_asks_for(self):
        def ask(root, *args):
            environment = {name: value for name, value in os.environ.items() if name != "SKYROOM_RUNTIME_ROOT"}
            return answer([SANDBOX, *args], env=environment | ({"SKYROOM_RUNTIME_ROOT": root} if root else {}))
        run = ("run", "--json", "--detach", "--headless", "--mute", "-p")
        listed = lambda root: {r["root"]: r for r in json.loads(ask(root, "runtimes", "--json").stdout)["runtimes"]}
        devices = lambda root: {d["name"] for d in json.loads(ask(root, "devices", "--json").stdout)["devices"]}
        skyroom("stop")
        self.addCleanup(skyroom, "stop")
        self.assertIn("No installed iOS runtime matches \\\"/nowhere\\\"", ask("/nowhere", *run, "nowhere", SUI).stdout)
        pid = skyroom_json("status")[1]["pid"]
        usual = json.loads(ask(None, *run, "usual", SUI).stdout)["runtime"]
        runtimes = listed(None)
        self.assertEqual([r["name"] for r in runtimes.values() if r["current"]], [usual])
        for root, runtime in runtimes.items():
            self.assertTrue(listed(root)[root]["current"])
            if runtime["name"] != usual:
                self.assertEqual(json.loads(ask(root, *run, runtime["build"], SUI).stdout)["runtime"], runtime["name"])
                self.assertEqual(json.loads(ask(None, "relaunch", "--json", "SUI", "-p", runtime["build"]).stdout)["runtime"], runtime["name"])
                for device in list(devices(None) - devices(root))[:1]:
                    self.assertIn("has no device type", ask(root, *run, "late", "-d", device, SUI).stdout)
        self.assertEqual(skyroom_json("status")[1]["pid"], pid)

    def test_gives_way_to_one_whose_server_was_the_app_itself(self):
        def put_outside(app):
            nested = os.path.join(app, "Contents", "Helpers", "SkyRoom.app")
            os.replace(os.path.join(nested, "Contents", "MacOS", "SkyRoom"), os.path.join(app, "Contents", "MacOS", "SkyRoom"))
            shutil.rmtree(nested)
        self.gives_way(put_outside)

    def test_is_no_child_of_the_client_that_starts_it_and_logs_a_sigterm(self):
        skyroom("stop")
        client = subprocess.Popen([SANDBOX, "run", "--headless", "--mute", "-p", "no-child", SUI], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.addCleanup(client.wait)
        self.addCleanup(client.kill)
        deadline = time.time() + 30
        while (status := skyroom_json("status")[1]).get("appCount") != 1:
            self.assertLess(time.time(), deadline)
            time.sleep(0.1)
        self.assertIsNone(client.poll())
        parent = subprocess.run(["ps", "-o", "ppid=", "-p", str(status["pid"])], capture_output=True, text=True).stdout
        self.assertEqual(parent.strip(), "1")
        os.kill(status["pid"], signal.SIGTERM)
        client.wait(30)
        environment = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout
        with open(re.search(r"SKYROOMD_LOG=(\S+)", environment)[1], errors="replace") as log:
            self.assertIn("[skyroomd] stopped by SIGTERM", log.read())

    def test_a_build_is_an_app_of_its_own(self):
        with open(os.path.join(ROOT, "resources", "Info.plist"), "rb") as file:
            installed = plistlib.load(file)
        for app, suffix in ("SkyRoom.app", ""), ("SkyRoom.app/Contents/Helpers/SkyRoom.app", ".server"):
            with open(os.path.join(ROOT, "build", app, "Contents", "Info.plist"), "rb") as file:
                info = plistlib.load(file)
            self.assertEqual((info["CFBundleIdentifier"], info["CFBundleName"]), ("com.tabonx.dev.skyroom" + suffix, "SkyRoom Dev"))
            self.assertFalse(info["CFBundleIdentifier"].startswith(installed["CFBundleIdentifier"]))

    def kinds(self):
        """SkyRooms called One, Two and, another version, Two: their skyroom with SKYROOMD_SOCKET, and the default sockets of One and Two"""
        directory = new_folder("kinds")
        self.addCleanup(shutil.rmtree, directory)
        folders = {kind: f"SkyRoomCheck{kind}{os.getpid()}" for kind in ("One", "Two")}
        for folder in folders.values():
            for parent in "Developer", "Logs":
                self.addCleanup(shutil.rmtree, os.path.expanduser(f"~/Library/{parent}/{folder}"), ignore_errors=True)
        sockets = {kind: os.path.expanduser(f"~/Library/Developer/{folder}/skyroomd.sock") for kind, folder in folders.items()}
        sockets["third"] = os.path.join(directory, "s.sock")
        tools = []
        for kind in "One", "Two", "Two":
            app, environment = self.copy(lambda app: self.rename(app, f"SkyRoom Check {kind} {os.getpid()}"))
            environment = {k: v for k, v in environment.items() if k not in ("SKYROOMD_SOCKET", "SKYROOMD_LOG", "SKYROOM_SERVER")}
            environment["SKYROOM_DATA"] = os.path.join(directory, "data")
            tools.append(lambda *args, socket=None, app=app, environment=environment: answer(
                [os.path.join(app, "Contents", "Helpers", "skyroom"), *args], env={**environment, **({"SKYROOMD_SOCKET": socket} if socket else {})}))
            tools[-1].app, tools[-1].environment = app, environment
        for path in sockets.values():
            self.addCleanup(self.end, path)
        return tools, sockets

    def server_at(self, path):
        """(pid, app) of what serves it, however it got there"""
        with socket.socket(socket.AF_UNIX) as s:
            if s.connect_ex(path):
                return None
            pid = s.getsockopt(0, 2)   # SOL_LOCAL, LOCAL_PEERPID
        command = subprocess.run(["ps", "-o", "command=", "-p", str(pid)], capture_output=True, text=True).stdout
        return pid, os.path.realpath(command.partition("/Contents/")[0])

    def end(self, path):
        server = self.server_at(path)
        if server:
            os.kill(server[0], signal.SIGTERM)
        self.gone(path)

    def gone(self, path):
        for _ in range(200):
            if not self.server_at(path) and not self.is_served(path):
                return
            time.sleep(0.05)
        self.fail(f"{self.server_at(path) or path} is still there")

    def is_served(self, path):
        """whether a server holds its lock, which it does until it has exited"""
        try:
            with open(f"{path}.serving", "a") as lock:
                fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except FileNotFoundError:
            return False
        except BlockingIOError:
            return True
        return False

    def serve(self, tool, path):
        subprocess.run(["sh", "-c", '"$0" --serve > /dev/null 2>&1 &', os.path.join(tool.app, "Contents", "MacOS", "SkyRoom")],
                       env={**tool.environment, "SKYROOMD_SOCKET": path}, check=True)
        for _ in range(600):
            server = self.server_at(path)
            if server:
                return server
            time.sleep(0.05)
        self.fail(f"no server at {path}")

    def test_what_a_skyroom_may_do_depends_on_the_socket(self):
        (one, two, newer), sockets = self.kinds()

        def given(place):
            return None if place == "Two" else sockets[place]

        def serving():
            return [place for place, path in sockets.items() if self.server_at(path)]

        for place, starts in ("Two", True), ("One", False), ("third", True):
            with self.subTest(place, server=None):
                done = two("runtimes", socket=given(place))
                if starts:
                    self.assertEqual((done.returncode, self.server_at(sockets[place])[1]), (0, two.app))
                    self.assertEqual(serving(), [place])
                else:
                    self.assertEqual(done.returncode, 3)
                    self.assertIn("isn't running", done.stderr)
                    self.assertEqual(serving(), [])
                self.end(sockets[place])
        for place, other, replaces in ("Two", one, True), ("One", newer, False), ("third", one, False), ("third", newer, True):
            path = sockets[place]
            with self.subTest(place, server=other.app, same_kind=other is newer):
                server = self.serve(other, path)
                done = other("run", "--detach", "--headless", "--mute", SUI, socket=path)
                self.assertEqual(done.returncode, 0, done.stderr)
                for step in "in use", "idle":
                    self.assertEqual(two("runtimes", socket=given(place)).returncode, 0, step)
                    status = json.loads(two("status", "--json", socket=given(place)).stdout)
                    status["app"] = os.path.realpath(status["app"])
                    if step == "idle" and replaces:
                        self.assertEqual((status["app"], self.server_at(path)[1]), (two.app, two.app))
                    else:
                        self.assertEqual(((status["pid"], status["app"]), self.server_at(path)), (server, server), step)
                    self.assertEqual(serving(), [place])
                    if step == "in use":
                        self.assertEqual(two("quit", "SUI", socket=given(place)).returncode, 0)
                self.assertEqual(two("stop", socket=given(place)).stdout, "stopped\n")
                self.gone(path)
            self.end(path)

    def test_leaves_the_server_of_another_kind_alone(self):
        """without a socket of its own, as an installed SkyRoom and a build are used, and with the other's from Copy for Agent"""
        (one, two, _), sockets = self.kinds()
        self.assertEqual((one("runtimes").stderr, two("runtimes").stderr), ("", ""))
        mine, others = self.server_at(sockets["Two"]), self.server_at(sockets["One"])
        self.assertEqual((mine[1], others[1]), (two.app, one.app))
        self.assertEqual(two("runtimes", socket=sockets["One"]).returncode, 0)
        self.assertEqual((self.server_at(sockets["Two"]), self.server_at(sockets["One"])), (mine, others))
        one("stop")
        self.gone(sockets["One"])
        folder = os.path.dirname(sockets["One"])
        os.symlink(folder, os.path.join(two.environment["SKYROOM_DATA"], "link"))
        for path in sockets["One"], folder.replace("SkyRoom", "skyroom") + "//skyroomd.sock", os.path.join(two.environment["SKYROOM_DATA"], "link", "skyroomd.sock"):
            for command in ["runtimes"], ["run", "--detach", "--headless", "--mute", SUI], ["profiles"], ["relaunch", "SUI"]:
                done = two(*command, socket=path)
                self.assertEqual((done.returncode, "its own skyroom" in done.stderr), (3, True), (path, command, done.stderr))
            self.assertFalse(json.loads(two("status", "--json", socket=path).stdout)["running"])
        two.environment["SKYROOM_SERVER"] = "/nowhere/SkyRoom.app/Contents/MacOS/SkyRoom"   # so that nothing opens
        self.assertEqual(two("hub", socket=sockets["One"]).returncode, 3)
        del two.environment["SKYROOM_SERVER"]
        self.assertIsNone(self.server_at(sockets["One"]))
        one("stop")
        self.assertEqual(self.server_at(sockets["Two"]), mine)
        self.assertEqual(one("runtimes").returncode, 0)
        self.assertEqual(self.server_at(sockets["One"])[1], one.app)

    def rename(self, app, name):
        subprocess.run(["plutil", "-replace", "CFBundleName", "-string", name, os.path.join(app, "Contents", "Info.plist")], check=True)
        subprocess.run(["codesign", "-f", "-s", "-", app], check=True, capture_output=True)

    def test_an_older_one_that_is_in_use_carries_on(self):
        directory = new_folder("older")
        self.addCleanup(shutil.rmtree, directory)
        contents = os.path.join(directory, "SkyRoom.app", "Contents")
        server, tool = os.path.join(contents, "MacOS", "SkyRoom"), os.path.join(contents, "Helpers", "skyroom")
        for path in server, tool:
            os.makedirs(os.path.dirname(path))
        shutil.copy(os.path.join(ROOT, "build", "tests", "oldserver"), server)
        with open(tool, "w", encoding="utf-8") as file:
            file.write('#!/bin/sh\necho "skyroom: unknown command $1" >&2\nexit 2\n')
        os.chmod(tool, 0o755)
        address = os.path.join(directory, "s.sock")
        older = subprocess.Popen([server, address], stdout=subprocess.PIPE, text=True)
        try:
            self.assertEqual(older.stdout.readline(), "ready\n")
            lines = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout.splitlines()
            environment = dict(line.removeprefix("export ").split("=", 1) for line in lines)
            environment = {**os.environ, **environment, "SKYROOMD_SOCKET": address}
            done = subprocess.run([os.path.join(ROOT, "build", "bin", "skyroom"), "runtimes"], env=environment, capture_output=True, text=True)
            self.assertEqual((done.returncode, done.stderr), (2, "skyroom: unknown command runtimes\n"))
        finally:
            older.kill()
            printed = older.communicate()[0]
        self.assertIn("retire", [json.loads(line)["action"] for line in printed.splitlines()])

    def copy(self, change=lambda app: None):
        """another SkyRoom.app for the sandbox, and its environment"""
        skyroom("stop")
        self.copies = getattr(self, "copies", 0) + 1
        directory = new_folder(f"copy-{self.copies}")
        self.addCleanup(shutil.rmtree, directory)
        app = os.path.join(os.path.realpath(directory), "SkyRoom.app")
        subprocess.run(["ditto", os.path.join(ROOT, "build", "SkyRoom.app"), app], check=True)
        change(app)
        lines = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout.splitlines()
        environment = dict(line.removeprefix("export ").split("=", 1) for line in lines)
        return app, {**os.environ, **environment, "SKYROOM_SERVER": os.path.join(app, "Contents", "MacOS", "SkyRoom")}

    def gives_way(self, change=lambda app: None):
        older, environment = self.copy(change)
        done = answer([os.path.join(older, "Contents", "Helpers", "skyroom"), "run", "--detach", "--headless", "--mute", SUI], env=environment)
        self.assertEqual(done.returncode, 0, done.stderr)
        before = skyroom_json("status")[1]
        self.assertEqual((os.path.realpath(before["app"]), before["appCount"]), (older, 1))
        done = skyroom("eval", "SUI", "1 + 1")
        self.assertEqual((done.stdout, done.stderr), ("2\n", ""))
        of_ios = ["run", "--detach", "--headless", "--mute", "--device", "iPhone", os.path.join(ROOT, "build", "xctest", "mac", "MacTest.app")]
        for command, says in (of_ios, "only with iOS apps"), (["eval", "--nonsense", "SUI"], "unknown option --nonsense"), (["eval"], "wrong arguments"), (["--version"], older.removeprefix("/private")):
            done = skyroom(*command)
            for text in says, "the installed one", os.path.join(ROOT, "build", "SkyRoom.app"), f"until these have quit: SUI (pid {skyroom_json('list')[1]['apps'][0]['pid']}, profile default)":
                self.assertIn(text, done.stdout + done.stderr)
        self.assertIn("the installed one", skyroom_json("eval", "--nonsense")[1]["error"]["message"])
        self.assertEqual(skyroom_json(*of_ios)[1]["error"]["code"], "ios_only")
        done = subprocess.run([os.path.join(older, "Contents", "Helpers", "skyroom"), "newer"], env={**environment, "SKYROOM_CALLED": "/the/newer.app"}, capture_output=True, text=True)
        self.assertRegex(done.stderr, r"^skyroom: unknown command newer.*\n.* until these have quit: SUI .*the installed one takes over, /the/newer.app")
        self.assertEqual(skyroom_json("quit", "SUI")[0], 0)
        skyroom("runtimes")
        after = skyroom_json("status")[1]
        self.assertEqual(os.path.realpath(after["app"]), os.path.realpath(os.path.join(ROOT, "build", "SkyRoom.app")))
        self.assertNotEqual(after["pid"], before["pid"])

    def test_starts_a_new_log_when_it_has_grown_large(self):
        skyroom("stop")
        environment = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout
        log = re.search("SKYROOMD_LOG=(.*)", environment)[1]
        self.addCleanup(os.remove, log + ".old")
        with open(log, "a", encoding="utf-8") as file:
            file.write("old\n" * (3 << 20))
        skyroom("runtimes")
        self.assertLess(os.path.getsize(log), 1 << 20)
        self.assertGreater(os.path.getsize(log + ".old"), 10 << 20)

    def test_stays_the_only_one_while_it_takes_no_more_connections(self):
        skyroom("runtimes")   # starts it
        pid = skyroom_json("status")[1]["pid"]
        environment = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout
        path = re.search("SKYROOMD_SOCKET=(.*)", environment)[1]
        waiting = []
        os.kill(pid, signal.SIGSTOP)
        try:
            with self.assertRaises(ConnectionRefusedError):
                while len(waiting) < 1000:
                    waiting.append(socket.socket(socket.AF_UNIX))
                    waiting[-1].connect(path)
            clients = [subprocess.Popen([SANDBOX, *command], stdout=subprocess.PIPE, text=True)
                       for command in (["status", "--json"], ["runtimes"])]   # which would start one
            time.sleep(2)
            self.assertEqual([client.poll() for client in clients], [None, None])
        finally:
            os.kill(pid, signal.SIGCONT)
            for connection in waiting:
                connection.close()
        self.assertEqual(json.loads(clients[0].communicate(timeout=30)[0])["pid"], pid)
        clients[1].communicate(timeout=30)
        self.assertEqual(skyroom_json("status")[1]["pid"], pid)

    def test_starts_without_the_shells_variables_and_folder(self):
        skyroom("stop")
        skyroom("runtimes", env={**os.environ, "SKYROOM_APP_IDLE": "1234", "API_TOKEN": "a-secret"})
        pid = skyroom_json("status")[1]["pid"]
        shown = subprocess.run(["ps", "-Eww", "-o", "command=", "-p", str(pid)], capture_output=True, text=True, check=True).stdout
        self.assertTrue("SKYROOM_APP_IDLE=1234" in shown)
        self.assertFalse("a-secret" in shown)
        folder = subprocess.run(["lsof", "-a", "-d", "cwd", "-p", str(pid), "-Fn"], capture_output=True, text=True, check=True).stdout
        self.assertEqual(folder.splitlines()[-1], "n/")

    def test_opens_the_interface_without_the_shells_variables(self):
        directory = new_folder("stub")
        self.addCleanup(shutil.rmtree, directory)
        contents, got = os.path.join(directory, "Stub.app", "Contents"), os.path.join(directory, "got")
        program = os.path.join(contents, "MacOS", "SkyRoom")
        os.makedirs(os.path.dirname(program))
        with open(os.path.join(contents, "Info.plist"), "wb") as file:
            plistlib.dump({"CFBundleExecutable": "SkyRoom", "CFBundleIdentifier": f"com.tabonx.skyroom.stub{os.getpid()}", "LSBackgroundOnly": True}, file)
        with open(program, "w", encoding="utf-8") as file:
            file.write(f"#!/bin/sh\nenv > {got}.partial\nmv {got}.partial {got}\n")
        os.chmod(program, 0o755)
        ours = {"SKYROOMD_SOCKET": os.path.join(directory, "s.sock"), "SKYROOM_DATA": directory, "SKYROOM_SERVER": program}
        subprocess.run([os.path.join(ROOT, "build", "bin", "skyroom"), "hub"], check=True,
                       env={**ours, "HOME": "/nowhere", "SKYROOM_DEVICE": "iPhone 18 Pro", "API_TOKEN": "secret"})
        deadline = time.monotonic() + 30
        while not os.path.exists(got) and time.monotonic() < deadline:
            time.sleep(0.1)
        with open(got, encoding="utf-8") as file:
            environment = dict(line.rstrip("\n").split("=", 1) for line in file if "=" in line)
        self.assertEqual({name: environment.get(name) for name in ours}, ours)
        self.assertEqual(environment["HOME"], os.path.expanduser("~"))
        self.assertNotIn("API_TOKEN", environment)
        self.assertNotIn("SKYROOM_DEVICE", environment)
