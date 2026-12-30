"""skyroom background-tasks: SystemTest's BGTaskScheduler requests, run on demand (docs/system.md)."""
import unittest

from system import AppTest, skyroom_json


class BackgroundTasks(AppTest):
    def setUp(self):
        self.launch()
        self.assertEqual(self.pending(), [])
        self.tap("Submit tasks")
        self.assertIn("no task undeclared: 3", self.wait("tasks submitted: [\"cleanup\", \"refresh\", \"slow\", \"stuck\"]"))

    def pending(self):
        return sorted(skyroom_json("background-tasks", self.app)[1]["tasks"], key=lambda task: task["id"])

    def run_task(self, *args):
        return skyroom_json("background-tasks", self.app, "run", *args)

    def test_list(self):
        self.assertEqual(self.pending(), [
            {"id": "cleanup", "kind": "processing"}, {"id": "refresh", "kind": "refresh", "earliest": "2096-10-02T07:06:40Z"},
            {"id": "slow", "kind": "refresh"}, {"id": "stuck", "kind": "refresh"}])

    def test_in_the_background(self):
        self.do("background")
        self.wait_until(self.suspended)
        status, done = self.run_task("refresh")
        self.assertEqual((status, done["success"], done["expired"]), (0, True, False))
        self.wait("task refresh: BGAppRefreshTask")
        self.assertEqual([task["id"] for task in self.pending()], ["cleanup", "slow", "stuck"])
        self.wait_until(self.suspended)
        self.assertIn("has submitted no request for refresh, only for", self.do("background-tasks", "run", "refresh", status=1))

    def test_failure(self):
        self.assertIn("failed after 0.", self.do("background-tasks", "run", "cleanup"))
        self.wait("task cleanup: BGProcessingTask")

    def test_expiration(self):
        _, done = self.run_task("slow", "--expire-after", "0.5")
        self.assertEqual((done["success"], done["expired"]), (False, True))
        self.assertAlmostEqual(done["seconds"], 0.5, delta=0.4)
        self.wait("task slow expired")

    def test_stuck(self):
        self.assertIn("stuck expired after 0.5 s and didn't end", self.do("background-tasks", "run", "stuck", "--expire-after", "0.5", status=1))

    def test_mistakes(self):
        self.assertIn("run takes the id", self.do("background-tasks", "run", status=2))
        self.assertIn("has to be above 0", self.do("background-tasks", "run", "slow", "--expire-after", "0", status=2))


if __name__ == "__main__":
    unittest.main()
