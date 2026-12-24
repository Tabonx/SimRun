"""alternate app icons: what an app is told of them, and that its choice lasts."""
import unittest

from system import AppTest


class Icons(AppTest):
    def test_choice(self):
        self.launch(arguments=("-show", "icons"))
        self.tap("Icon none")
        self.wait("icon changed: none")
        for name, answer in (("Night", "changed: Night"), ("Missing", "NSCocoaErrorDomain 4: Night")):
            self.tap(f"Icon {name}")
            self.wait(f"icon {answer}")
        self.launch(arguments=("-show", "icons"))
        self.assertEqual(self.eval("objc.describe(objc.send(objc.send('UIApplication', 'sharedApplication'), 'alternateIconName'))"), "Night")
        self.tap("Icon none")
        self.wait("icon changed: none")

    def test_none_declared(self):
        self.app = "SystemUIKit"
        self.launch()
        self.assertEqual(self.eval("objc.send(objc.send('UIApplication', 'sharedApplication'), 'supportsAlternateIcons')"), "false")


if __name__ == "__main__":
    unittest.main()
