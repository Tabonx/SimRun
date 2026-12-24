"""The status bar over an app: its color follows what is behind it (docs/fidelity.md)."""
import os
import tempfile
import unittest

from system import AppTest, pixel

BATTERY = (0.885, 0.0366)


class StatusBar(AppTest):
    def battery(self):
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "screen.png")
            self.do("screenshot", "-o", path)
            return pixel(path, *BATTERY)[1]

    def test_is_dark_over_a_light_app(self):
        self.launch("-d", "iPhone 17 Pro")
        self.eval("app.waitForIdle()")
        self.assertEqual(self.battery(), (0, 0, 0))

    def test_is_white_over_an_app_that_is_dark_and_still_from_its_first_frame(self):
        self.launch("-d", "iPhone 17 Pro", arguments=("-show", "dark"))
        self.eval("app.waitForIdle()")
        self.assertEqual(self.battery(), (255, 255, 255))

    def test_is_mirrored_in_an_arabic_device_and_not_in_an_arabic_app(self):
        arabic = ("-AppleLanguages", "(ar)", "-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES")
        self.launch("-d", "iPhone 17 Pro", arguments=arabic)
        self.eval("app.waitForIdle()")
        self.assertEqual(self.battery(), (0, 0, 0))
        self.launch("-d", "iPhone 17 Pro", "--set", "locale=ar")
        self.eval("app.waitForIdle()")
        self.assertNotEqual(self.battery(), (0, 0, 0))


if __name__ == "__main__":
    unittest.main()
