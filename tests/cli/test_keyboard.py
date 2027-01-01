"""The software keyboard of apps in several profiles."""
import unittest

from skyroom import SUI, launch, skyroom


class Keyboard(unittest.TestCase):
    def test_a_word_left_in_one_profile_is_still_corrected_in_another(self):
        script = """await app.set({ keyboard: 'software' });
            const field = app.getByRole('textbox').first();
            await field.tap();
            for (let i = 0; i < 20; i++) {
              if (i % 5 === 0) {   // kbd may have started too late for the word before
                for (const name of [...(i ? ['delete', 'delete', 'delete'] : []), ...'Teh']) {
                  await app.getByRole('key', { name, exact: true }).tap();
                }
                await expect(field).toHaveValue('Teh');   // the keyboard takes keys from the start
              }
              if (/ "The" selected/.test(await app.snapshot())) return;
              await sleep(500);
            }
            throw new Error('Teh is not corrected')"""
        for profile in ("keys1", "keys2"):
            with self.subTest(profile):
                self.assertEqual(launch("-p", profile, SUI)[0], 0)
                self.addCleanup(skyroom, "quit", "SUI", "-p", profile)
                done = skyroom("eval", "SUI", "-p", profile, script)
                self.assertEqual(done.returncode, 0, done.stderr)
                skyroom("quit", "SUI", "-p", profile)
