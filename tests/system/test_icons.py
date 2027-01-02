"""The app's icon: what an app is told of its alternate ones, that its choice lasts, and the quick actions the app gives it."""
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

    def test_quick_actions(self):
        self.app = "SystemUIKit"
        self.launch()
        self.assertEqual(self.eval("""
            const app = objc.send('UIApplication', 'sharedApplication'), titles = () => objc.send(objc.send(app, 'shortcutItems'), 'valueForKey:', 'localizedTitle');
            const seen = [titles()];
            const item = objc.send(objc.send('UIMutableApplicationShortcutItem', 'alloc'), 'initWithType:localizedTitle:', 'bake', 'Bake');
            objc.send(app, 'setShortcutItems:', objc.send('NSArray', 'arrayWithObject:', item));
            objc.send(item, 'setLocalizedTitle:', 'Changed');
            seen.push(titles());
            objc.send(app, 'setShortcutItems:', null);
            seen.push(titles());
            return JSON.stringify(seen)"""), '[[],["Bake"],[]]')


if __name__ == "__main__":
    unittest.main()
