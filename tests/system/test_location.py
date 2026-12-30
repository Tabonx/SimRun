"""skyroom location, and the app's right to know it: the runtime's own locationd answers (docs/system.md)."""
import re
import unittest

from system import AppTest, skyroom_json

PRAGUE = "50.0875, 14.4213 ±5 at 0.0 m/s, course -1, altitude 0, simulated yes"


class Location(AppTest):
    def setUp(self):
        self.launch(arguments=("-show", "location"))
        self.do("privacy", "reset", "location")
        self.do("location", "clear")
        self.wait_until(lambda: self.right() == ("not asked", "not asked"))
        self.events()

    def right(self):
        services = skyroom_json("privacy", self.app)[1]
        return services["location"], services["location-always"]

    def allow(self):
        self.tap("Allow location")
        self.wait("location authorization 4 accuracy 0")

    def test_asked_and_told(self):
        self.allow()
        self.assertEqual(self.right(), ("allowed", "only while in use"))
        self.do("location", "set", "50.0875,14.4213")
        self.tap("Locate once")
        self.wait(f"location {PRAGUE}")
        self.tap("Follow location")
        self.wait(f"live {PRAGUE}")
        self.do("location", "set", "-33.86,-151.21")
        self.assertIn("live -33.8600, -151.2100", "\n".join(self.wait_for("live -33")))

    def wait_for(self, start, seconds=15):
        got = []

        def came():
            got.extend(self.events())
            return any(e.startswith(start) for e in got)
        self.wait_until(came, seconds)
        return got

    def test_always(self):
        self.allow()
        self.tap("Always allow location")
        self.wait("location authorization 3 accuracy 0")
        self.assertEqual(self.right(), ("allowed", "allowed"))

    def test_revoked(self):
        self.do("privacy", "revoke", "location")
        self.tap("Update location")
        self.assertIn("location authorization 2 accuracy 1", self.wait("location failed: kCLErrorDomain 1"))
        self.do("location", "set", "50.0875,14.4213")
        self.do("privacy", "grant", "location")
        self.wait(f"location {PRAGUE}")

    def test_route(self):
        self.allow()
        self.tap("Update location")
        self.do("location", "start", "--speed", "140", "50.0800,14.4213", "50.0900,14.4213")
        self.wait_for("location 50.0900", 20)
        north = [float(n) for n in re.findall(r"event: location (\d+\.\d+),", self.log())]
        north = north[north.index(min(north)):]   # the first fix may be the last one known, as on a device
        self.assertEqual(north, sorted(north))
        between = {n for n in north if 50.08 < n < 50.09}
        self.assertGreater(len(between), 5, "a fix each second, on the way between the points")

    def test_nowhere(self):
        self.assertIn("latitude from -90 to 90", self.do("location", "set", "95,14", status=1))
        self.assertIn("latitude from -90 to 90", self.eval("system.setLocation({ lat: 50, lng: 14 }).catch(String)"))
        self.assertIn("takes an object", self.eval("system.setLocation('50,14').catch(String)"))
        for wrong in (("set", "50"), ("set", "50,14x"), ("set",), ("start", "50,14"), ("start", "--speed", "0", "50,14", "51,14"),
                      ("clear", "50,14"), ("there", "50,14")):
            self.do("location", *wrong, status=2)


if __name__ == "__main__":
    unittest.main()
