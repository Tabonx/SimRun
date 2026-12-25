"""simrun icloud: NSUbiquitousKeyValueStore of SystemTest's profiles, as devices of an account (docs/system.md)."""
import json
import os
import shutil
import unittest
import uuid

from system import AppTest, simrun

STORE = "objc.send('NSUbiquitousKeyValueStore', 'defaultStore')"


class Device(AppTest):
    """SystemTest in a profile of its own"""

    def __init__(self, test, profile):
        super().__init__()
        self.profile = profile
        test.addCleanup(simrun, "profiles", "delete", self.app, profile)
        test.addCleanup(self.doCleanups)

    def start(self):
        self.launch("-p", self.profile)
        self.eval(f"objc.send({STORE}, 'synchronize')")

    def quit(self):
        simrun("quit", self.app, "-p", self.profile)

    def do(self, command, *args, status=0):
        return super().do(command, "-p", self.profile, *args, status=status)

    def set(self, key, value):
        self.eval(f"objc.send({STORE}, 'setObject:forKey:', {json.dumps(value)}, {json.dumps(key)})")

    def remove(self, key):
        self.eval(f"objc.send({STORE}, 'removeObjectForKey:', {json.dumps(key)})")

    def get(self, key):
        return json.loads(self.eval(f"JSON.stringify(objc.send({STORE}, 'objectForKey:', {json.dumps(key)}) ?? null)"))


class KeyValueStore(unittest.TestCase):
    def setUp(self):
        self.account = f"test-{uuid.uuid4()}"
        self.addCleanup(shutil.rmtree, f"{os.environ['SIMRUN_DATA']}/Library/SimRun/iCloud/{self.account}.account", ignore_errors=True)
        self.phone, self.pad = Device(self, "cloud-phone"), Device(self, "cloud-pad")

    def test_signed_out(self):
        self.phone.start()
        self.phone.set("name", "Ada")
        self.assertEqual(self.phone.get("name"), "Ada")
        self.assertEqual(self.phone.do("icloud"), "signed out\n")
        self.phone.start()
        self.assertEqual(self.phone.get("name"), "Ada")
        self.phone.remove("name")
        self.pad.start()
        self.assertIsNone(self.pad.get("name"))
        self.phone.start()
        self.assertIsNone(self.phone.get("name"))
        self.assertNotIn("cloud", self.phone.log())

    def test_two_devices(self):
        self.phone.start()
        self.phone.set("name", "Ada")
        self.assertEqual(self.phone.do("icloud", "sign-in", self.account), f"signed in as {self.account}\n")
        self.phone.wait("cloud reason 3: []")
        self.assertEqual(self.phone.get("name"), "Ada")

        self.pad.start()
        self.pad.set("name", "Eve")
        self.pad.set("color", "red")
        self.phone.set("name", "Grace")   # the newer one
        self.pad.do("icloud", "sign-in", self.account)
        self.assertEqual(self.pad.wait('cloud reason 0: ["name"]')[-2:], ["cloud reason 3: []", 'cloud reason 0: ["name"]'])
        self.assertEqual(self.pad.get("name"), "Grace")
        self.phone.wait('cloud reason 0: ["color"]')
        self.assertEqual(self.phone.get("color"), "red")

        self.pad.remove("color")
        self.phone.wait('cloud reason 0: ["color"]')
        self.assertIsNone(self.phone.get("color"))
        self.assertNotIn('"color"', self.pad.log())   # hears of the other's changes only

        self.pad.do("icloud", "sign-out")
        self.pad.wait("cloud reason 3: []")
        self.assertIsNone(self.pad.get("name"))
        self.pad.set("name", "Eve")
        self.assertEqual(self.phone.get("name"), "Grace")

    def test_while_closed(self):
        for device in (self.phone, self.pad):
            device.start()
            device.quit()
            self.assertEqual(device.do("icloud", "sign-in", self.account), f"signed in as {self.account}\n")
        self.phone.start()
        self.phone.set("name", "Ada")
        self.pad.start()
        self.pad.wait('cloud reason 0: ["name"]')
        self.assertEqual(self.pad.get("name"), "Ada")
        self.pad.start()
        self.assertEqual(self.pad.get("name"), "Ada")
        self.assertNotIn("cloud", self.pad.log())   # it has heard of it

    def test_full(self):
        self.phone.start()
        self.phone.eval(f"objc.send({STORE}, 'setObject:forKey:', 'x'.repeat(2 << 20), 'big')")
        self.phone.wait('cloud reason 2: ["big"]')
        self.assertIsNone(self.phone.get("big"))

    def test_mistakes(self):
        self.phone.start()
        self.phone.do("icloud", "sign-in", self.account)
        for wrong in (["sign-in"], ["sign-in", ""], ["signin", self.account]):
            self.assertIn("sign-in <account>, or sign-out", self.phone.do("icloud", *wrong, status=2))
        self.assertIn("icloud takes", self.phone.eval("system.icloud('sign-in', 5).catch(String)"))
        self.assertEqual(self.phone.do("icloud"), f"signed in as {self.account}\n")
        self.assertIn("No app", simrun("icloud", "NoSuchApp").stderr)


if __name__ == "__main__":
    unittest.main()
