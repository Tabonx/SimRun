"""the settings an app starts with (docs/fidelity.md)"""
import unittest

from system import AppTest


class Settings(AppTest):
    def test_accessibility_is_on_before_the_app_runs(self):
        options = [x for key in ("increase-contrast", "bold-text") for x in ("--set", f"{key}=on")]
        self.launch(*options, arguments=("-accessibility",))
        self.eval("app.waitForIdle()")
        events = self.events()
        self.assertEqual(events[0], "contrast true, bold true, motion false, VoiceOver false")
        self.assertNotIn("contrast changed", events)
        self.do("set", "increase-contrast=off")
        self.wait("contrast changed")

    def test_voiceover(self):
        self.launch("--set", "voiceover=on", arguments=("-accessibility",))
        self.wait("contrast false, bold false, motion false, VoiceOver true")
        for value in "off", "on":
            self.do("set", f"voiceover={value}")
            on = str(value == "on").lower()
            self.assertIn(f"VoiceOver {on}", self.wait(f"SwiftUI's VoiceOver {on}"))

    def test_time_zone(self):
        """the order and the values are the Simulator's (iOS 27.2) after its Darwin notifications"""
        def moved(zone, midnight):
            return [f"time zone {zone} {zone} {zone} {zone} {midnight} main true",
                    "told of a significant time change", f"significant time change {zone}"]

        self.launch("--time-zone", "America/New_York", "--set", "time-zone=UTC", "--date", "2031-05-06T07:08:00Z")
        self.eval("app.waitForIdle()")
        self.assertFalse([e for e in self.events() if "time" in e])
        self.assertEqual(self.eval("new Date(0).getHours()"), "0")
        self.do("set", "time-zone=Asia/Tokyo")
        self.assertEqual(self.wait("significant time change Asia/Tokyo"), moved("Asia/Tokyo", "09:00"))
        self.assertEqual(self.eval("[new Date(0).getHours(), new Date().toISOString().slice(0, 13)].join(' ')"), "9 2031-05-06T07")
        self.assertIn("a time zone (Europe/Prague)", self.do("set", "time-zone=Mars/Base", status=1))
        self.assertEqual(self.do("set"), "time-zone=Asia/Tokyo\n")
        self.do("set", "locale=cs")   # starts the app again
        self.wait("launched")
        self.assertEqual(self.eval("new Date(0).getHours()"), "9")
        self.events()
        self.do("set", "time-zone=default")
        self.assertEqual(self.wait("significant time change America/New_York"), moved("America/New_York", "19:00"))


if __name__ == "__main__":
    unittest.main()
