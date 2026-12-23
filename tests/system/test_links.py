"""simrun openurl: custom schemes and universal links, in a running app, a suspended one and one that isn't running."""
import unittest

from system import AppTest


class SwiftUI(AppTest):
    def test_running(self):
        self.launch()
        self.do("openurl", "systemtest://a/b?c=d%20e")
        self.assertIn("url systemtest://a/b?c=d%20e", self.events())
        self.do("openurl", "https://example.com/path?x=1")
        self.wait("link https://example.com/path?x=1")

    def test_cold(self):
        self.launch("--open-url", "systemtest://cold")
        self.wait("url systemtest://cold")

    def test_cold_universal_link(self):
        self.launch("--open-url", "https://sub.example.org/cold")
        self.wait("link https://sub.example.org/cold")

    def test_exited(self):
        self.launch()
        self.do("quit")
        self.assertIsNone(self.described())
        self.do("openurl", "systemtest://again")
        self.seen = 0
        self.wait("url systemtest://again")

    def test_from_a_script(self):
        self.launch()
        self.eval("system.openURL('systemtest://script')")
        self.wait("url systemtest://script")

    def test_refused(self):
        self.launch()
        for url, why in (("mailto:a@example.com", "doesn't declare the scheme mailto"),
                         ("https://example.net/", "no associated domain applinks:example.net"),
                         ("https://example.org/", "no associated domain applinks:example.org"),
                         ("nonsense", "isn't a URL")):
            self.assertIn(why, self.do("openurl", url, status=1))
        self.assertFalse([e for e in self.events() if e.startswith(("url", "link"))])


class UIKit(AppTest):
    app = "SystemUIKit"

    def test_scene_delegate(self):
        self.launch("--open-url", "systemuikit://cold")
        self.assertEqual(self.wait("did become active"),
                         ["connect", "connect url systemuikit://cold from (null)", "will enter foreground", "did become active"])
        self.do("openurl", "systemuikit://front")
        self.assertEqual(self.events(), ["open url systemuikit://front from (null)"])
        self.do("background")
        self.wait_until(self.suspended)
        self.events()
        self.do("openurl", "systemuikit://back")   # in the order the Simulator sends them, iOS 27.2
        self.assertEqual(self.wait("did become active"),
                         ["open url systemuikit://back from (null)", "will enter foreground", "did become active"])
        self.do("openurl", "https://example.com/link")
        self.wait("continue link https://example.com/link")


if __name__ == "__main__":
    unittest.main()
