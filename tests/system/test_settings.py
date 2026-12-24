"""the settings an app starts with (docs/fidelity.md)"""
import unittest

from system import AppTest


class Settings(AppTest):
    def test_accessibility_is_on_before_the_app_runs(self):
        options = [x for key in ("increase-contrast", "bold-text") for x in ("--set", f"{key}=on")]
        self.launch(*options, arguments=("-accessibility",))
        self.eval("app.waitForIdle()")
        events = self.events()
        self.assertEqual(events[0], "contrast true, bold true, motion false")
        self.assertNotIn("contrast changed", events)
        self.do("set", "increase-contrast=off")
        self.wait("contrast changed")


if __name__ == "__main__":
    unittest.main()
