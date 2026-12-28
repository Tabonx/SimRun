"""`simrun mcp` over its own protocol (docs/reference.md)."""
import base64
import os
import plistlib
import shutil
import signal
import struct
import subprocess
import tempfile
import time
import unittest

from simrun import FAIL_TEST, MCP, ROOT, SUI, running, simrun


def tearDownModule():
    simrun("stop")


class Protocol(unittest.TestCase):
    def setUp(self):
        self.mcp = MCP()

    def tearDown(self):
        self.assertEqual(self.mcp.close(), 0)

    def test_handshake(self):
        for asked, answered in (("2025-06-18", "2025-06-18"), ("1999-01-01", "2025-11-25")):
            result = self.mcp.request("initialize", {"protocolVersion": asked, "capabilities": {}})["result"]
            self.assertEqual(result["protocolVersion"], answered)
        self.mcp.notify("notifications/initialized", {})
        for tool in self.mcp.request("tools/list")["result"]["tools"]:
            self.assertLessEqual(set(tool["inputSchema"]["required"]), set(tool["inputSchema"]["properties"]))

    def test_mistakes(self):
        self.mcp.write("nonsense")
        self.assertEqual(self.mcp.receive()["error"]["code"], -32700)
        self.mcp.write("[]")
        self.assertEqual(self.mcp.receive()["error"]["code"], -32600)
        self.assertEqual(self.mcp.request("no/such")["error"]["code"], -32601)
        self.assertEqual(self.mcp.request("tools/call", {"name": "x"})["error"]["code"], -32602)
        for tool, arguments, message in (("tap", {}, "No app has been launched"), ("launch", {}, "needs `app`"),
                                         ("launch", {"app": 1}, "of type string"), ("launch", {"app": "x", "arguments": [1]}, "of type array"),
                                         ("launch", {"app": "x", "environment": {"OS_ACTIVITY_DT_MODE": 1}}, "its values strings"),
                                         ("tap", {"where": "x"}, "no argument `where`"), ("swipe", {"direction": "north"}, "up, down, left, right")):
            worked, text, _ = self.mcp.call(tool, **arguments)
            self.assertFalse(worked)
            self.assertIn(message, text)


class Driving(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mcp = MCP()
        worked, text, _ = cls.mcp.call("launch", app=SUI, device="iPhone 18 Pro", environment={"GREETING": "hello"}, waitFor="Row 0")
        assert worked and 'button "Row 0"' in text, text

    @classmethod
    def tearDownClass(cls):
        assert cls.mcp.close() == 0
        assert not running(), "the session's app quits with it"

    def test_acts_and_shows_the_result(self):
        worked, text, _ = self.mcp.call("type", text='"Ahoj"', target='getByRole("textbox")', submit=True)
        self.assertTrue(worked, text)
        self.assertIn(r'value="\"Ahoj\""', text)
        ref = next(line for line in text.splitlines() if "Increment" in line).split()[0]
        self.assertIn("Count: 1", self.mcp.call("tap", target=ref)[1])
        worked, text, _ = self.mcp.call("tap", target="Nothing like it")
        self.assertFalse(worked)
        self.assertIn("no element matches", text)
        self.assertTrue(self.mcp.call("swipe", direction="up")[0])

    def test_screenshot_is_in_points(self):
        sizes = []
        for arguments in ({}, {"scale": 3}):
            image = self.mcp.call("screenshot", **arguments)[2][0]
            sizes.append(struct.unpack(">II", base64.b64decode(image["data"])[16:24]))
        self.assertEqual(sizes, [(402, 874), (1206, 2622)])

    def test_eval(self):
        script = 'objc.send(objc.send(objc.send("NSProcessInfo", "processInfo"), "environment"), "objectForKey:", "GREETING")'
        self.assertEqual(self.mcp.call("eval", script=script)[:2], (True, "hello"))
        self.assertEqual(self.mcp.call("eval", script="while (true) {}", timeout=1)[0], False)

    def test_eval_films(self):
        worked, _, images = self.mcp.call("eval", film=True, script="await app.getByRole('button', { name: 'Row 3' }).tap()")
        self.assertTrue(worked)
        self.assertGreater(struct.unpack(">II", base64.b64decode(images[0]["data"])[16:24])[0], 700, "several stills in a row")
        self.assertFalse(self.mcp.call("eval", film=True, script="await app.getByTestId('BackButton').tap(); throw 1")[0])

    def test_system(self):
        worked, text, _ = self.mcp.call("system", operation="privacy", arguments={"action": "revoke", "service": "camera"})
        self.assertEqual((worked, text), (True, '{"camera":"denied"}'))
        worked, text, _ = self.mcp.call("system", operation="openurl", arguments={"url": "undeclared://x"})
        self.assertFalse(worked)
        self.assertIn("undeclared", text)
        for operation in ("lock", "unlock"):
            self.assertTrue(self.mcp.call("system", operation=operation)[0])

    def test_cancelled_call(self):
        slow = self.mcp.send_call("eval", script="await sleep(60000)")
        dropped = self.mcp.send_call("eval", script="globalThis.dropped = true")
        after = self.mcp.send_call("eval", script="typeof dropped")
        self.mcp.notify("notifications/cancelled", {"requestId": dropped})
        ping = self.mcp.send("ping")
        self.assertEqual(self.mcp.receive()["id"], ping, "answered while a call runs")
        self.mcp.notify("notifications/cancelled", {"requestId": slow})
        reply = self.mcp.receive()
        self.assertEqual((reply["id"], reply["result"]["content"][0]["text"]), (after, "undefined"))


class Ending(unittest.TestCase):
    def test_crash(self):
        mcp = MCP()
        worked, text, _ = mcp.call("launch", app=FAIL_TEST, arguments=["abort"])
        self.assertFalse(worked)
        for part in ("crashed (SIGABRT)", " main + ", "FailTest: abort"):
            self.assertIn(part, text)
        self.assertEqual(mcp.close(), 0)

    def test_an_app_that_a_link_launches(self):
        mcp = MCP()
        self.assertTrue(mcp.call("launch", app=os.path.join(ROOT, "build", "apps", "SystemTest.app"))[0])
        self.assertTrue(mcp.call("quit")[0])
        worked, text, _ = mcp.call("system", operation="openurl", arguments={"url": "systemtest://from-mcp"})
        self.assertTrue(worked, text)
        self.assertIn('"name":"SystemTest"', text)
        self.assertEqual(mcp.close(), 0)
        self.assertEqual(running(), [])

    def test_an_app_started_again_by_name(self):
        for quits in (False, True):
            with self.subTest(quits_first=quits):
                mcp = MCP()
                self.assertTrue(mcp.call("launch", app=FAIL_TEST)[0])
                if quits:
                    self.assertTrue(mcp.call("quit", app="FailTest")[0])
                worked, text, _ = mcp.call("relaunch", app="FailTest")
                self.assertTrue(worked, text)
                self.assertEqual(mcp.close(), 0)
                self.assertEqual(running(), [])

    def test_an_app_started_again_after_a_start_that_failed(self):
        app = os.path.join(tempfile.mkdtemp(prefix="simrun-mcp-", dir="/tmp"), "FailTest.app")
        self.addCleanup(shutil.rmtree, os.path.dirname(app))
        shutil.copytree(FAIL_TEST, app)
        executable = os.path.join(app, os.path.basename(plistlib.load(open(os.path.join(app, "Info.plist"), "rb"))["CFBundleExecutable"]))
        broken = os.path.join(FAIL_TEST, os.path.basename(executable))

        def build(source):
            os.remove(executable)
            shutil.copy(source, executable)
            subprocess.run(["codesign", "-s", "-", "-f", app], check=True, capture_output=True)

        for fails, starts in (("abort", ("launch", "relaunch", "system")), ("blank", ("launch", "relaunch"))):
            for first in starts:
                with self.subTest(first, fails=fails):
                    simrun("quit", "FailTest")
                    mcp = MCP()
                    arguments = {"app": app, "arguments": [fails], "timeout": 10}
                    if first != "launch":
                        build(os.path.join(SUI, "SUI"))
                        worked, text, _ = mcp.call("launch", **arguments)
                        self.assertTrue(worked, text)
                        arguments = {"app": "FailTest", "timeout": 3}
                    if first == "system":
                        self.assertTrue(mcp.call("quit")[0])
                        arguments = {"app": "FailTest", "operation": "openurl", "arguments": {"url": "failtest://x"}}
                    build(broken)
                    self.assertFalse(mcp.call(first, **arguments)[0])
                    self.assertEqual(running(), [])
                    build(os.path.join(SUI, "SUI"))
                    worked, text, _ = mcp.call("relaunch", app="FailTest")
                    self.assertTrue(worked, text)
                    self.assertEqual(mcp.close(), 0)
                    self.assertEqual(running(), [])

    def test_leaves_the_apps_of_others(self):
        simrun("run", "--detach", "--headless", "--mute", os.path.join(ROOT, "build", "apps", "SystemTest.app"))
        self.addCleanup(simrun, "quit", "SystemTest")
        for quits, tool, arguments in ((False, "relaunch", {}), (True, "relaunch", {}),
                                       (True, "system", {"operation": "openurl", "arguments": {"url": "systemtest://x"}})):
            with self.subTest(tool, quits_first=quits):
                mcp = MCP()
                if quits:
                    self.assertTrue(mcp.call("quit", app="SystemTest")[0])
                worked, text, _ = mcp.call(tool, app="SystemTest", **arguments)
                self.assertTrue(worked, text)
                self.assertTrue(mcp.call("snapshot")[0], "what it started is what it acts on")
                self.assertEqual(mcp.close(), 0)
                self.assertEqual(running(), ["SystemTest"])

    def test_killed_or_closed_in_the_middle(self):
        for end in (MCP.close, lambda mcp: mcp.process.send_signal(signal.SIGTERM) or mcp.close()):
            mcp = MCP()
            self.assertTrue(mcp.call("launch", app=FAIL_TEST)[0])
            mcp.send_call("eval", script="await sleep(60000)")
            time.sleep(0.5)
            self.assertEqual(end(mcp), 0)
            self.assertEqual(running(), [])


if __name__ == "__main__":
    unittest.main()
