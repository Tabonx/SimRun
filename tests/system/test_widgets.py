"""skyroom widgets: SystemTest's widget extension, SystemWidgets, drawn into images (docs/system.md)."""
import os
import tempfile
import unittest

from system import AppTest, pixel, skyroom, skyroom_json


class Widgets(AppTest):
    def setUp(self):
        self.share("-d", "iPhone 17 Pro")
        self.images = tempfile.TemporaryDirectory()
        self.addCleanup(self.images.cleanup)

    def draw(self, *options, status=0):
        got, value = skyroom_json("widgets", self.app, "-o", self.images.name, *options)
        self.assertEqual(got, status, value)
        return value

    def test_list(self):
        _, value = skyroom_json("widgets", self.app)
        colors, broken, *_ = value["widgets"]
        self.assertEqual((colors["kind"], colors["name"], colors["description"]), ("colors", "Colors", "Red, then blue"))
        self.assertEqual((colors["families"], broken["families"]), (["small", "medium", "extraLarge", "circular"], ["large"]))

    def test_timeline(self):
        timeline, = self.draw("--kind", "colors", "--family", "small")["widgets"][0]["timelines"]
        self.assertEqual([entry["date"] for entry in timeline["entries"]], ["2001-01-01T00:00:00Z", "2001-01-01T01:00:00Z"])
        (size, (red, _, blue)), (_, (red_later, _, blue_later)) = (pixel(entry["path"], 0.2, 0.2) for entry in timeline["entries"])
        self.assertEqual(size, (474, 474))
        self.assertTrue(red > 200 > 100 > blue and blue_later > 200 > 100 > red_later, (red, blue, red_later, blue_later))

    def test_dark_and_limit(self):
        timelines = self.draw("--kind", "colors", "--dark", "--limit", "1")["widgets"][0]["timelines"]
        self.assertEqual([(t["family"], t["count"], len(t["entries"])) for t in timelines], [("small", 2, 1), ("medium", 2, 1), ("circular", 2, 1)])
        _, (red, green, blue) = pixel(timelines[1]["entries"][0]["path"], 0.2, 0.2)
        self.assertTrue(green > 150 and red < 100, (red, green, blue))

    def test_defaults_of_a_siri_intent(self):
        timeline, = self.draw("--kind", "painted")["widgets"][0]["timelines"]
        _, (red, _, blue) = pixel(timeline["entries"][0]["path"], 0.2, 0.2)
        self.assertTrue(blue > 200 > 100 > red, (red, blue))

    def test_extra_large_on_an_ipad(self):
        self.launch("-d", "iPad Air 11-inch (M3)")
        timeline, = self.draw("--kind", "colors", "--family", "extraLarge", "--limit", "1")["widgets"][0]["timelines"]
        self.assertEqual(pixel(timeline["entries"][0]["path"], 0.2, 0.2)[0], (1431, 684))

    def test_shares_the_profile_of_the_app(self):
        self.addCleanup(skyroom, "profiles", "delete", self.app, "other")
        for write in [True, False]:
            for profile in ["default", "other"]:
                self.launch("-p", profile, **({"WORD": profile} if write else {}))
                shared = skyroom_json("widgets", self.app)[1]["widgets"][2]["description"]
                self.assertEqual(shared, f"file {profile}, defaults {profile}, keychain {profile}")

    def test_the_clock_of_the_app(self):
        for clock in ["1", "20", "manual", "jump"]:
            self.launch("--clock", clock, "--date", "2031-05-06T07:08:00Z")
            timeline, = self.draw("--kind", "now")["widgets"][0]["timelines"]
            self.assertRegex(timeline["entries"][0]["date"], "^2031-05-06T07:", clock)

    def test_health(self):
        self.draw("--kind", "now")
        self.wait_until(lambda: "health in a widget: false" in self.log() and "SkyRoom has no Health" in self.log())

    def test_mistakes(self):
        for options, message in ((("--kind", "none"), "no widget none"), (("--family", "huge"), "no family huge"),
                                 (("--kind", "colors", "--family", "large"), "No widget comes in the family large")):
            self.assertIn(message, self.do("widgets", "-o", self.images.name, *options, status=1))
        self.assertIn("-o", self.do("widgets", "--dark", status=2))
        self.assertIn("above 0", self.do("widgets", "-o", self.images.name, "--limit", "0", status=2))

    def test_extension_crashes(self):
        self.assertIn("exited (Trace/BPT trap", self.do("widgets", "-o", self.images.name, "--kind", "broken", status=1))
        self.assertEqual(skyroom_json("widgets", self.app, "-o", self.images.name, "--kind", "broken")[0], 1)
        self.assertEqual(self.draw("--kind", "colors", "--limit", "1")["widgets"][0]["kind"], "colors")


class WithoutWidgets(AppTest):
    app = "SystemUIKit"

    def test_says_so(self):
        self.launch()
        self.assertIn("no widget extension", self.do("widgets", status=1))


if __name__ == "__main__":
    unittest.main()
