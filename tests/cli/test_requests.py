"""What the server answers to requests that aren't as its table has them (src/host/skyroomd/server/requests.m)."""
import ast
import os
import plistlib
import re
import socket
import struct
import subprocess
import unittest

from skyroom import ROOT, SANDBOX, skyroom

# of each type: a value, and some that aren't
VALUES = {
    "String": ("x", [1]),
    "Bool": (True, [1, "true"]),
    "Number": (1, [True, "1"]),
    "Strings": (["x"], ["x", [1]]),
    "TwoNumbers": ([1, 2], ["1,2", [1], [1, "2"]]),
    "Variables": ({"A": "b"}, [["A=b"], {"A": 1}]),
    "JSON": ({"a": 1}, ["{}", {"a": b""}]),
}


def table():
    with open(os.path.join(ROOT, "src/host/skyroomd/server/requests.m")) as file:
        text = re.sub(r"(?m)//.*$", "", file.read())
    actions = re.findall(r'@"(\w+)": Action\(@selector\(\w+:client:\), (@\{.*?\})\)', text, re.S)
    return {name: ast.literal_eval(re.sub(r": (\w+)", r': "\1"', fields.replace("@", ""))) for name, fields in actions}


def right(kind):
    return {key: right(of) for key, of in kind.items() if not key.endswith("?")} if isinstance(kind, dict) else VALUES[kind][0]


def wrong(kind):
    """(the field in the answer, a wrong value)"""
    if not isinstance(kind, dict):
        return [("", value) for value in VALUES[kind][1]]
    found = [("", "x")]
    for field, of in kind.items():
        key, others = field.rstrip("?"), right(kind)
        found += [(f".{key}{path}", {**others, key: value}) for path, value in wrong(of)]
        if key == field:
            found.append((f".{key}", {k: v for k, v in others.items() if k != key}))
    return found


class Requests(unittest.TestCase):
    def setUp(self):
        skyroom("runtimes")   # starts it
        self.addCleanup(skyroom, "stop")
        environment = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout
        self.socket = re.search("SKYROOMD_SOCKET=(.*)", environment)[1]

    def ask(self, request):
        with socket.socket(socket.AF_UNIX) as connection:
            connection.settimeout(10)
            connection.connect(self.socket)
            data = plistlib.dumps(request, fmt=plistlib.FMT_BINARY)
            connection.sendall(struct.pack("=I", len(data)) + data)
            with connection.makefile("rb") as answer:
                return plistlib.loads(answer.read(struct.unpack("=I", answer.read(4))[0]))

    def test_refuses_each_field_of_a_wrong_type_or_missing(self):
        actions = table()
        self.assertGreater(len(actions), 20)
        for action, fields in actions.items():
            for path, request in wrong(fields)[1:]:
                with self.subTest(action=action, request=request):
                    answer = self.ask({**request, "action": action})
                    self.assertEqual(answer.get("code"), "usage", answer)
                    self.assertTrue(answer["error"].startswith(f"{action}: {path[1:]} has to be "), answer)

    def test_refuses_what_it_does_not_know(self):
        for request in {"action": "bogus"}, {"action": 1}, {}:
            self.assertEqual(self.ask(request)["code"], "failed")
        self.assertEqual(self.ask({"action": "run", "argv": ["/bin/ls"]})["code"], "usage")   # nor detach, nor stdio

    def test_looks_into_a_guarded_folder_only_for_a_person_in_its_window(self):
        environment = subprocess.run([SANDBOX, "env"], capture_output=True, text=True).stdout
        app = os.path.join(re.search("SKYROOM_DATA=(.*)", environment)[1], "guarded", "None.app")
        run = {"action": "run", "argv": [app], "detach": True}
        self.assertIn("a folder that macOS guards", self.ask({**run, "owner": "claude"})["error"])
        self.assertIn("No such file", self.ask({**run, "owner": "SkyRoom"})["error"])

    def test_takes_no_connection_once_it_has_answered_stop(self):
        self.assertEqual(self.ask({"action": "stop"}), {"ok": True})
        with self.assertRaises(FileNotFoundError):
            self.ask({"action": "list"})
        done = skyroom("profiles")
        self.assertEqual(done.returncode, 0, done.stderr)


if __name__ == "__main__":
    unittest.main()
