"""The status bar over an app: its color follows what is behind it (docs/fidelity.md)."""
import os
import tempfile
import unittest

from system import AppTest, pixel, skyroom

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

    def test_its_clock_follows_the_time_zone(self):
        def screen(*settings, zone, date="2031-05-06T07:08:00Z"):
            self.launch("--clock", "manual", "--date", date, "--time-zone", zone, arguments=("-show", "dark"))
            self.eval("app.waitForIdle()")
            if settings:
                self.do("set", *settings)
                self.eval("app.waitForIdle()")
            path = os.path.join(directory, "-".join([zone, date, *settings]).replace("/", "-") + ".png")
            self.do("screenshot", "-o", path)
            return path

        with tempfile.TemporaryDirectory() as directory:
            there, moved, before = screen(zone="Asia/Tokyo"), screen("time-zone=Asia/Tokyo", zone="UTC"), screen(zone="UTC")
            self.assertEqual(skyroom("diff", "--exact", there, moved).returncode, 0)
            self.assertEqual(skyroom("diff", "--exact", there, before).returncode, 1)
            changing, other = (screen("time=9:41", zone="Europe/Prague", date=date) for date in ("2031-03-30T00:30:00Z", "2031-05-06T07:08:00Z"))
            self.assertEqual(skyroom("diff", "--exact", changing, other).returncode, 0, "summer time began that day")

    def test_tells_the_app_how_high_it_is(self):
        manager = ("objc.send(objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'connectedScenes'), 'anyObject'),"
                   " 'statusBarManager')")
        for device, height in (("iPad Air 11-inch (M3)", 32), ("iPhone 17 Pro", 54), ("iPhone SE (3rd generation)", 20)):
            with self.subTest(device):
                self.launch("-d", device)
                frame = self.eval(f"objc.describe(objc.send({manager}, 'valueForKey:', 'statusBarFrame'))")
                self.assertIn(f"{height}}}}}", frame)


if __name__ == "__main__":
    unittest.main()
