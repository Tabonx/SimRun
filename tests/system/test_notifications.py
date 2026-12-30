"""Local notifications, skyroom push, notifications and privacy. What the app is told, and the settings and errors it
sees, are what the Simulator gave the same app on iOS 27.2."""
import json
import os
import tempfile
import time
import unittest

from system import AppTest, skyroom, skyroom_json

ALERT = {"aps": {"alert": {"title": "Hello", "body": "there"}, "badge": 5, "category": "message"}, "id": "alert"}
SILENT = {"aps": {"content-available": 1}, "id": "silent"}


class Notifications(AppTest):
    def setUp(self):
        if self.share():
            self.do("foreground")
        self.eval("system.privacy('reset', 'notifications')")
        self.do("notifications", "clear")

    def allow(self):
        self.tap("Allow notifications")
        self.wait("notifications allowed: true")

    def push(self, payload, *args, status=0):
        with tempfile.NamedTemporaryFile("w", suffix=".json") as f:
            json.dump(payload, f)
            f.flush()
            return self.do("push", f.name, *args, status=status)

    def listed(self):
        return skyroom_json("notifications", self.app)[1]

    def test_not_allowed(self):
        self.tap("List notifications")
        self.wait("settings: authorization 0, alert 0, badge 0, sound 0, style 0, list 0, lock 0, previews 0, critical 0, "
                  "time sensitive 0, scheduled 0, car 0, announcement 0, direct 0")
        self.tap("Notify now")
        events = self.wait('will present now "Title of now" (no trigger)')
        time.sleep(0.3)
        self.assertIn("Code=2003", "\n".join(events + self.events()))
        self.assertEqual(self.listed()["delivered"], [])
        self.assertIn("skyroom privacy com.tabonx.skyroom.systemtest grant notifications", self.push(ALERT))
        self.assertIn("not allowed yet", self.push(ALERT, "--tap", status=1))

    def test_revoked(self):
        self.do("privacy", "revoke", "notifications")
        self.tap("Allow notifications")
        self.wait("notifications allowed: false")
        self.assertEqual(skyroom_json("privacy", self.app)[1]["notifications"], "denied")

    def test_granted_before_the_app_asks(self):
        self.do("privacy", "grant", "notifications")
        self.tap("List notifications")
        self.assertIn("authorization 2, alert 2, badge 2, sound 2, style 1", "\n".join(self.wait("delivered: []")))
        self.do("background")
        self.push(ALERT)
        self.assertEqual(self.listed()["badge"], 5)

    def test_nothing_to_deliver_or_tap_when_revoked(self):
        self.allow()
        self.tap("Notify at noon")
        self.wait("scheduled noon")
        self.do("privacy", "revoke", "notifications")
        self.assertIn("notifications are denied", self.do("notifications", "deliver", "noon", status=1))
        self.do("quit")
        self.assertIn("notifications are denied", self.push(ALERT, "--tap", status=1))
        self.assertFalse([e for e in self.events() if e.startswith("response")])

    def test_push_to_fetch_for_and_tap(self):
        self.allow()
        self.do("background")
        both = {**ALERT, "aps": {**ALERT["aps"], **SILENT["aps"]}}
        self.push(both, "--tap")
        events = self.wait("phase active")
        response = 'response com.apple.UNNotificationDefaultActionIdentifier to a UUID "Hello" (UNPushNotificationTrigger)'
        self.assertEqual([e for e in events if e.startswith(("remote", "response"))], ["remote notification alert", response])
        self.assertIn("no alert to tap", self.push(SILENT, "--tap", status=1))

    def test_scheduled(self):
        self.allow()
        self.tap("Notify in 2 seconds")
        self.assertEqual([n["id"] for n in self.listed()["pending"]], ["soon"])
        self.wait('will present soon "Title of soon" (UNTimeIntervalNotificationTrigger)')
        now = self.listed()
        self.assertEqual(([n["id"] for n in now["delivered"]], now["pending"]), (["soon"], []))
        self.tap("List notifications")
        events = self.wait('categories: ["message"]')
        self.assertIn("settings: authorization 2, alert 2, badge 2, sound 2, style 1, list 2, lock 2, previews 0, critical 0, "
                      "time sensitive 0, scheduled 1, car 0, announcement 1, direct 0", events)

    def test_time_has_passed(self):
        self.allow()
        self.tap("Notify at noon")
        self.wait("scheduled noon")
        self.tap("Notify yesterday")
        self.wait("scheduled noon")   # without an error, and in place of the one that would come
        listed = self.listed()
        self.assertEqual([n["id"] for n in listed["pending"]], ["every yesterday"])
        self.assertEqual(listed["delivered"], [])

    def test_time_zone(self):
        skyroom("quit", self.app)
        self.launch("--clock", "manual", "--date", "2031-05-06T08:00", "--time-zone", "UTC")
        self.allow()
        self.tap("Notify at noon")
        self.wait("scheduled noon")
        self.assertEqual(self.listed()["pending"][0]["next"], "2031-05-06T12:00:00Z")
        self.do("set", "time-zone=Asia/Tokyo")   # 17:00
        self.assertEqual(self.listed()["pending"][0]["next"], "2031-05-07T12:00:00+09:00")
        self.do("set", "time-zone=default")
        self.eval("await app.clock.fastForward('02:00:00')")
        self.do("set", "time-zone=Europe/Moscow")   # from 10:00 to 13:00
        listed = self.listed()
        self.assertEqual(listed["pending"][0]["next"], "2031-05-07T12:00:00+03:00")
        self.assertEqual(listed["delivered"], [])

    def test_delivered_early(self):
        self.allow()
        self.tap("Notify at noon")
        self.wait("scheduled noon")
        self.do("notifications", "deliver", "noon")
        self.wait('will present noon "Title of noon" (UNCalendarNotificationTrigger)')
        self.assertEqual([n["id"] for n in self.listed()["pending"]], ["noon"])   # it repeats
        self.assertIn("No pending notification nope", self.do("notifications", "deliver", "nope", status=1))

    def test_due_while_suspended(self):
        self.allow()
        self.tap("Notify in 2 seconds")
        self.do("background")
        self.wait_until(self.suspended)
        time.sleep(1.5)
        self.assertEqual([n["id"] for n in self.listed()["delivered"]], ["soon"])
        self.do("notifications", "tap")
        events = self.wait("phase active")
        self.assertIn('response com.apple.UNNotificationDefaultActionIdentifier to soon "Title of soon" (UNTimeIntervalNotificationTrigger)', events)
        self.assertFalse([e for e in events if e.startswith("will present")])
        self.assertEqual(self.listed()["delivered"], [])

    def test_actions(self):
        self.allow()
        self.push(ALERT)
        self.do("background")
        self.push(ALERT)
        self.assertEqual(self.listed()["badge"], 5)
        self.do("notifications", "tap", "--text", "on my way")
        self.wait('response reply "on my way" to a UUID "Hello" (UNPushNotificationTrigger)')
        self.assertEqual(self.eval("(await system.state()).state"), "background")
        self.assertIn("no action nope (category message: later, reply)", self.do("notifications", "tap", "--action", "nope", status=1))
        self.do("notifications", "tap", "--action", "later")
        self.wait('response later to a UUID "Hello" (UNPushNotificationTrigger)')
        self.assertIn("No notification has been delivered", self.do("notifications", "tap", status=1))

    def test_push(self):
        self.allow()
        self.assertIn("banner", self.push(ALERT))
        self.wait('will present a UUID "Hello" (UNPushNotificationTrigger)')
        self.push(SILENT)
        self.wait("remote notification silent")
        self.do("background")
        self.wait_until(self.suspended)
        self.push(SILENT)
        self.wait("remote notification silent")
        self.assertIn('an \"aps\" object', self.push({"alert": "x"}, status=1))
        self.assertIn("iOS would drop it", self.push({"aps": {}}, status=1))
        self.assertIn("can't be read", self.do("push", "nowhere.json", status=1))

    def test_tapped_in_front(self):
        self.allow()
        tapped = 'response com.apple.UNNotificationDefaultActionIdentifier to a UUID "Hello" (UNPushNotificationTrigger)'
        self.assertIn("as: banner", self.push({**ALERT, "present": 16}))
        self.assertEqual(self.listed()["delivered"], [])
        self.do("notifications", "tap")
        self.wait(tapped)
        self.assertIn("didn't have it shown", self.do("notifications", "tap", status=1))
        self.push({**ALERT, "present": 16}, "--tap")
        self.wait(tapped)
        self.assertIn("nothing to tap", self.push({**ALERT, "present": 2}, "--tap", status=1))

    def test_launched_by_a_tap(self):
        self.allow()
        self.do("quit")
        self.push(ALERT, status=6)
        self.push(ALERT, "--tap")
        self.log_start = self.seen = 0   # launched again, with a new log
        events = self.wait("phase active")
        self.assertIn('response com.apple.UNNotificationDefaultActionIdentifier to a UUID "Hello" (UNPushNotificationTrigger)', events)

    def test_device_token(self):
        self.tap("Register for remote notifications")
        self.wait("device token of 32 bytes")


if __name__ == "__main__":
    unittest.main()
