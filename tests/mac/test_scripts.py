"""Several scripts at once in a macOS app: what one asks for, says and holds down stays its own."""
import subprocess
import unittest

from test_picture import APP, SANDBOX, WindowTest, skyroom

TURNS_THE_RUN_LOOP = "objc.send(objc.send('NSRunLoop', 'currentRunLoop'), 'runUntilDate:', objc.send('NSDate', 'dateWithTimeIntervalSinceNow:', 2))"


class TwoScriptsTest(WindowTest):
    def beside(self, script, *options):
        """a script that has begun"""
        other = subprocess.Popen([SANDBOX, "eval", *APP, *options, "console.log('begun'); " + script], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(other.communicate)
        self.assertEqual(other.stdout.readline(), "begun\n")
        return other


class ScriptsTest(TwoScriptsTest):
    def setUp(self):
        self.open("Controls", "'openWindow:', 'controls'")

    def test_a_request_during_a_call_of_another_script(self):
        for script, status, said in ((f"return await app.screenshot({{ path: '{self.path}' }})", 0, self.path + "\n"),
                                     ("return (await app.audit()).length >= 0", 0, "true\n"),
                                     ("app.waitForIdle(); return 1", 0, "1\nwarning: app.waitForIdle at script.js:1:28 was not awaited: the script went on before it had finished\n"),
                                     ("throw new Error('mine')", 1, "Error: mine\n    at script.js:1:28\n")):
            with self.subTest(script):
                other = self.beside(f"{TURNS_THE_RUN_LOOP}; return 'done'")
                done = skyroom("eval", *APP, "--timeout", "15", "await null; " + script)
                self.assertEqual((done.returncode, done.stdout + done.stderr), (status, said))
                self.assertEqual(other.communicate(), ("done\n", ""))

    def test_a_failure_tells_what_had_reached_the_app(self):
        script = """await app.getByRole('textbox', { name: 'Password' }).fill('hunter2');
            await app.getByRole('checkbox', { name: 'Gift' }).click({ modifiers: ['Shift'] });
            await app.getByRole('slider', { name: 'Volume' }).fill('50');
            await app.getByText('Nope').click({ timeout: 100 })"""
        done = skyroom("eval", *APP, script)
        self.assertEqual(done.returncode, 1)
        self.assertRegex(done.stderr, r"\nAlready sent to the app: getByRole\('textbox', { name: 'Password' }\)\.fill\(…\); "
                                      r"getByRole\('checkbox', { name: 'Gift' }\)\.tap\({ modifiers: \['Shift'\] }\); getByRole\('slider', { name: 'Volume' }\)\.fill\(…\)\n$")

    def test_an_action_that_nothing_came_of_had_reached_the_app(self):
        self.open("Covered", "'openWindow:', 'covered'")
        done = skyroom("eval", *APP, "await app.getByRole('checkbox', { name: 'Cover' }).check(); await app.getByRole('button', { name: 'Below' }).tap()")
        self.assertRegex(done.stderr, r"(?s)nothing in the app takes the click.*Already sent to the app: .*'Cover' }\)\.tap\(\); .*'Below' }\)\.tap\(\)\n$")

    def test_the_mouse_stays_down_when_another_script_is_stopped(self):
        other = self.beside("""const volume = app.getByRole('slider', { name: 'Volume' });
            await volume.fill('0');
            const { x, y, width, height } = await volume.boundingBox();
            console.log('drags');
            await app.swipe(x + 10, y + height / 2, x + width - 2, y + height / 2, { duration: 3000 });
            return await volume.inputValue()""")
        self.assertEqual(other.stdout.readline(), "drags\n")
        self.assertEqual(skyroom("eval", *APP, "--timeout", "1", "await app.press('Escape').catch(() => {}); await sleep(1e6)").returncode, 5)
        self.assertEqual(other.communicate(), ("100\n", ""))


class StuckScriptTest(TwoScriptsTest):
    """Each test ends with a modal loop, after which the app's first click is lost, so none of them clicks."""
    CLOSE = ("const application = objc.send('NSApplication', 'sharedApplication'), alert = objc.send(application, 'modalWindow'); "
             "objc.send(application, 'stopModal'); objc.send(alert, 'close'); return 'closed'")
    MODAL = "objc.send(objc.send('NSAlert', 'new'), 'runModal')"

    def test_one_that_waits_goes_on_when_the_stuck_one_is_stopped(self):
        stuck = self.beside(self.MODAL, "--timeout", "4")
        done = skyroom("eval", *APP, "--timeout", "1", "1 + 1")
        self.assertEqual((done.returncode, done.stderr), (5, "The script timed out after 1 s\n    waiting for another script, which is in a call that hasn't returned\n"))
        done = skyroom("eval", *APP, "--timeout", "20", self.CLOSE)
        self.assertEqual((done.stdout, done.stderr), ("closed\n", ""))
        self.assertIn("timed out after 4 s", stuck.communicate()[1])

    def test_a_modal_loop_of_a_script_that_has_ended(self):
        self.assertEqual(self.script(f"setTimeout(() => {self.MODAL}, 0); return 1"), 1)
        done = skyroom("eval", *APP, "--timeout", "10", self.CLOSE)
        self.assertEqual((done.stdout, done.stderr), ("closed\n", ""))

    def test_scripts_that_were_stopped_do_nothing_once_the_call_returns(self):
        later = "await null; await null; await sleep(10); globalThis.late = 'went on'"
        for script, *options in ((f"{self.MODAL}; {later}", "--snapshot"), (later,)):
            done = skyroom("eval", *APP, "--timeout", "1", *options, script)
            self.assertIn("timed out after 1 s", done.stderr)
        done = skyroom("eval", *APP, "--timeout", "10", self.CLOSE)
        self.assertEqual((done.stdout, done.stderr), ("closed\n", ""))
        self.assertEqual(self.script("await sleep(500); return globalThis.late ?? 'nothing'"), "nothing")

    def test_what_a_script_awaits_during_a_call_of_one_that_is_over(self):
        self.open("Controls", "'openWindow:', 'controls'")
        call = TURNS_THE_RUN_LOOP.replace("', 2)", "', 4)")
        for script, status in ((call, 5), ("await null; " + call, 5), (f"setTimeout(async () => {{ await null; {call} }}, 0)", 0)):
            with self.subTest(script):
                other = self.beside(script, "--timeout", "1")
                other.communicate()
                self.assertEqual(other.returncode, status)
                done = skyroom("eval", *APP, "--timeout", "15", "await null; await sleep(50); return (await app.audit()).length >= 0")
                self.assertEqual((done.stdout, done.stderr), ("true\n", ""))


if __name__ == "__main__":
    unittest.main()
