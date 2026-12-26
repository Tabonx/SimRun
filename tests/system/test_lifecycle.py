"""background, foreground, lock, memory-warning and quit: what the app is told, and that it is suspended as iOS would."""
import subprocess
import time
import unittest

from system import AppTest, simrun


class Lifecycle(AppTest):
    def process_state(self):
        return subprocess.run(["ps", "-o", "stat=", "-p", str(self.described()["pid"])], capture_output=True, text=True).stdout[:1]

    def test_suspended_and_woken(self):
        self.launch()
        self.tap("Heartbeat")
        self.wait("beat")
        self.do("background")
        self.assertIn("phase background", self.events())
        self.wait_until(self.suspended)
        self.assertEqual(self.process_state(), "T")
        self.events()
        time.sleep(1)
        self.assertEqual(self.events(), [])
        self.assertEqual(simrun("state", "save", self.app, "asleep").returncode, 0)
        self.assertEqual(self.process_state(), "T")
        # a script wakes it for as long as it runs
        self.assertEqual(self.eval("(await system.state()).state"), "background")
        self.wait_until(self.suspended)
        self.do("foreground")
        self.wait("beat")
        self.assertFalse(self.suspended())

    def test_background_task(self):
        self.launch()
        self.tap("Background task")
        self.do("background")
        time.sleep(1.5)
        self.assertFalse(self.suspended())
        self.assertIn('"test"', self.eval("(await system.state()).assertions"))
        self.wait("background task done, in the background")
        self.wait_until(self.suspended)

    def test_background_time_is_up(self):
        self.launch(SYSTEM_BACKGROUND_SECONDS="6")
        self.tap("Background task that never ends")
        self.do("background")
        self.wait("background task expires")
        self.wait_until(lambda: self.described() is None)
        self.assertIn("its background time was up", self.do("logs"))

    def test_locked(self):
        self.launch()
        self.do("lock")
        events = self.events()
        self.assertLess(events.index("phase background"), events.index("protected data goes"))
        self.do("unlock")
        self.assertIn("protected data is back: true", self.wait("phase active"))

    def test_a_setting_leaves_it_in_front(self):
        self.launch()
        self.assertEqual(self.eval("""let behind = 0;
            for (let i = 0; i < 20; i++) {
              await system.perform('background');
              const back = system.perform('foreground');
              await new Promise(resolve => setTimeout(resolve, 0));   // the change comes right after it
              await app.set({ appearance: i % 2 ? 'dark' : 'light' }); await back;
              behind += (await system.state()).state === 'background';
            }
            return behind"""), "0")
        self.do("background")
        self.do("set", "orientation=landscape-left")
        self.assertEqual(self.eval("(await system.state()).state"), "background")

    def test_memory_warning(self):
        self.launch()
        self.do("memory-warning")
        self.assertIn("memory warning", self.events())

    def test_quit(self):
        self.launch()
        start = time.time()
        self.do("quit")
        self.wait("will terminate")
        self.wait_until(lambda: self.described() is None)
        self.assertLess(time.time() - start, 1.5)

    def test_quit_suspended(self):
        self.launch()
        self.do("background")
        self.wait_until(self.suspended)
        self.do("quit")   # as on iOS, a suspended app isn't told
        self.wait_until(lambda: self.described() is None)
        self.assertNotIn("will terminate", self.events())


if __name__ == "__main__":
    unittest.main()
