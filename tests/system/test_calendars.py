"""EventKit: the app's own calendars and reminders, which the runtime's calaccessd and remindd keep (docs/system.md)."""
import glob
import os
import unittest

from system import AppTest, skyroom


class Calendars(AppTest):
    def setUp(self):
        self.addCleanup(skyroom, "profiles", "delete", self.app, self._testMethodName)
        self.addCleanup(skyroom, "state", "delete", self.app, "one of each")
        self.addCleanup(self.quit)
        self.again()

    def tell(self, button):
        """what the app says once the button is tapped"""
        said = self.events()
        self.tap(button)
        said.clear()
        self.wait_until(lambda: said.extend(self.events()) or said, 30)
        return said[0]

    def again(self, *options, **env):
        self.start("-p", self._testMethodName, *options, arguments=("-show", "calendars"), **env)

    def test_saved(self):
        self.assertEqual(self.tell("List"), "list: [] []")
        self.assertEqual(self.tell("Ask for the calendar"), "asked: true, calendar 3, reminders 0")
        self.assertEqual(self.tell("Ask for reminders"), "asked: true, calendar 3, reminders 3")
        self.assertEqual(self.tell("Add"), "added: event true, reminder true")
        self.assertEqual(skyroom("state", "save", self.app, "one of each").returncode, 0)
        self.assertEqual(self.tell("Add"), "added: event true, reminder true")
        self.again()
        self.assertEqual(self.tell("List"), 'list: ["Lunch", "Lunch"] ["Milk", "Milk"]')
        self.assertEqual(skyroom("state", "restore", self.app, "one of each").returncode, 0)
        self.again()
        self.assertEqual(self.tell("List"), 'list: ["Lunch"] ["Milk"]')

    def test_editor(self):
        self.tell("Ask for the calendar")
        self.tap("Edit")
        self.eval("await app.getByTestId('title-field').first().fill('Dinner'); await app.getByTestId('add-button').tap()")
        self.wait("editor: saved")
        self.assertEqual(self.tell("List"), 'list: ["Dinner"] []')

    def test_denied(self):
        self.do("privacy", "revoke", "calendar")
        self.assertEqual(self.tell("Ask for the calendar"), "asked: false, calendar 2, reminders 0")
        self.assertEqual(self.tell("Ask for reminders"), "asked: true, calendar 2, reminders 3")
        self.assertEqual(self.tell("Add"), "added: event false, reminder true")
        self.do("privacy", "grant", "calendar")
        self.assertEqual(self.tell("Add"), "added: event true, reminder true")
        self.assertEqual(self.tell("List"), 'list: ["Lunch"] ["Milk", "Milk"]')
        self.do("privacy", "revoke", "calendar")
        self.assertEqual(self.tell("List"), 'list: [] ["Milk", "Milk"]')

    def test_only_to_add(self):
        self.assertEqual(self.tell("Ask to add events"), "asked: true, calendar 4, reminders 0")
        self.assertEqual(self.tell("Add"), "added: event true, reminder false")
        self.assertEqual(self.tell("List"), "list: [] []")
        self.assertEqual(self.tell("Ask for the calendar"), "asked: true, calendar 3, reminders 0")
        self.assertEqual(self.tell("List"), 'list: ["Lunch"] []')

    def again_with_ios(self):
        self.again("--set", "springboard=on", OS_ACTIVITY_DT_MODE="1")   # its log tells how far a question got

    def ask(self, *names):
        """without waiting for an answer"""
        self.eval(f"for (const name of {list(names)}) await app.getByRole('button', {{ name, exact: true }}).activate()")

    def answer(self, name):
        self.eval(f"springboard.getByRole('button', {{ name: {name!r}, exact: true }}).tap()")

    def test_asked_by_ios(self):
        self.again_with_ios()
        self.ask("Ask to add events")
        self.answer("Allow")
        self.wait("asked: true, calendar 4, reminders 0")
        self.ask("Ask for the calendar")
        self.eval("springboard.getByRole('button', { name: 'Allow Full Access' }).waitFor()")
        self.again_with_ios()   # before there is an answer
        self.assertEqual(self.tell("Ask to add events"), "asked: true, calendar 4, reminders 0")
        self.ask("Ask for the calendar")
        self.answer("Don\u2019t Allow")
        self.wait("asked: false, calendar 4, reminders 0")
        self.do("privacy", "reset", "calendar")
        self.ask("Ask for the calendar")
        self.answer("Allow Full Access")
        self.wait("asked: true, calendar 3, reminders 0")

    def test_asked_at_once(self):
        self.again_with_ios()
        self.ask("Ask to add events", "Ask for the calendar")
        self.answer("Allow")
        self.answer("Keep Add Only")
        self.assertIn("asked: true, calendar 4, reminders 0", self.wait("asked: false, calendar 4, reminders 0"))

    def test_asked_for_more_beside_another(self):
        self.again_with_ios()
        self.ask("Ask to add events")
        self.answer("Allow")
        self.wait("asked: true, calendar 4, reminders 0")
        self.ask("Ask for reminders", "Ask for the calendar")
        self.answer("Allow")
        self.answer("Allow Full Access")
        self.wait("asked: true, calendar 3, reminders 3")

    def test_ios_cannot_ask(self):
        [app] = glob.glob(f"{os.environ['SKYROOM_DATA']}/Containers/Data/Profiles/*/{self._testMethodName}/Library/SkyRoom")
        in_the_way = f"{app}/SpringBoard"
        open(in_the_way, "w").close()
        self.again_with_ios()
        self.ask("Ask for the calendar")
        self.wait("asked: false, calendar 0, reminders 0", 30)
        os.remove(in_the_way)
        self.ask("Ask for the calendar")
        self.answer("Allow Full Access")
        self.wait("asked: true, calendar 3, reminders 0")


if __name__ == "__main__":
    unittest.main()
