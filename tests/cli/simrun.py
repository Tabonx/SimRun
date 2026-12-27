"""What the tests here share: this checkout's simrun (tools/sandbox), and a minimal MCP client."""
import atexit
import json
import os
import queue
import shutil
import subprocess
import tempfile
import threading

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SANDBOX = os.path.join(ROOT, "tools", "sandbox")
SUI = os.path.join(ROOT, "build", "apps", "SUI.app")
OVERLAYS = os.path.join(ROOT, "build", "apps", "Overlays.app")


def fail_test():
    """FailTest with an executable name of its own: macOS stops writing crash reports at 25 for one name."""
    directory = tempfile.mkdtemp(prefix="simrun-cli-", dir="/tmp")
    atexit.register(shutil.rmtree, directory, ignore_errors=True)
    app, name = os.path.join(directory, "FailTest.app"), f"FailTest{os.getpid()}"
    shutil.copytree(os.path.join(ROOT, "build", "apps", "FailTest.app"), app)
    os.rename(os.path.join(app, "FailTest"), os.path.join(app, name))
    subprocess.run(["plutil", "-replace", "CFBundleExecutable", "-string", name, os.path.join(app, "Info.plist")], check=True)
    subprocess.run(["codesign", "-s", "-", "-f", app], check=True, capture_output=True)
    return app


FAIL_TEST = fail_test()


def simrun(*args, **options):
    return subprocess.run([SANDBOX, *args], capture_output=True, text=True, timeout=120, **options)


def simrun_json(*args):
    """(exit status, the object on stdout)"""
    done = simrun(*args, "--json") if args[0] != "run" else simrun("run", "--json", *args[1:])
    return done.returncode, json.loads(done.stdout)


def running():
    return [app["name"] for app in simrun_json("list")[1]["apps"]]


class MCP:
    def __init__(self):
        self.process = subprocess.Popen([SANDBOX, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.messages = queue.Queue()
        self.last_id = 0
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self.process.stdout:
            self.messages.put(json.loads(line))

    def write(self, line):
        self.process.stdin.write(line + "\n")
        self.process.stdin.flush()

    def notify(self, method, params):
        self.write(json.dumps({"jsonrpc": "2.0", "method": method, "params": params}))

    def send(self, method, params=None):
        self.last_id += 1
        self.write(json.dumps({"jsonrpc": "2.0", "id": self.last_id, "method": method, "params": params or {}}))
        return self.last_id

    def receive(self):
        return self.messages.get(timeout=90)

    def request(self, method, params=None):
        ident = self.send(method, params)
        reply = self.receive()
        assert reply["id"] == ident, reply
        return reply

    def send_call(self, tool, **arguments):
        return self.send("tools/call", {"name": tool, "arguments": arguments})

    def call(self, tool, **arguments):
        """(whether it worked, its text, its images)"""
        result = self.request("tools/call", {"name": tool, "arguments": arguments})["result"]
        text = "\n".join(c["text"] for c in result["content"] if c["type"] == "text")
        return result["isError"] is False, text, [c for c in result["content"] if c["type"] == "image"]

    def close(self):
        self.process.stdin.close()
        status = self.process.wait(20)
        self.process.stdout.close()
        return status
