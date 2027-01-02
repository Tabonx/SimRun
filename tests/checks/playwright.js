// check: app=SUI min=26.0 timeout=120
// check: covers=src/script/js/
// playwright.js — what agents write from memory of Playwright: its names work, and an error names the right one.

const throwsMatching = async (f, re) => {
  try {
    await f();
  } catch (e) {
    if (re.test(String(e))) {
      return;
    }
    throw e;
  }
  throw new Error(`expected an error matching ${re}`);
};

const toggle = page.getByRole('switch', { name: 'A toggle' });
await toggle.check();
await expect(toggle).toBeChecked();
await toggle.uncheck();
await expect(toggle).not.toBeChecked();
await toggle.click();
await expect(toggle).toHaveValue('on');
expect(await toggle.textContent()).toBe(await toggle.text());
expect((await toggle.boundingBox()).width).toBeGreaterThan(0);
await page.waitForTimeout(10);
await page.getByRole('button', { name: 'Row 1' }).click();
await expect(page.getByText('Detail 1')).toBeVisible();
await page.goBack();
await expect(toggle).toBeVisible();
await throwsMatching(() => page.goBack(), /no back button/);

const rows = [1, 2, 3].map(n => page.getByRole('button', { name: `Row ${n}`, exact: true })), missing = page.getByTestId('missing');
await expect(rows[2].or(rows[0]).or(rows[1])).toHaveCount(3);
expect(await rows[2].or(rows[0]).first().text()).toBe('Row 1');
await expect(rows[0].or(rows[0])).toHaveCount(1);
await missing.or(toggle).click();
await expect(toggle.or(missing)).not.toBeChecked();
await toggle.check();
await throwsMatching(() => rows[1].or(rows[0]).tap(), /'Row 2', exact: true \}\)\.or\(getByRole\('button', .*'Row 1'.*\) matches 2 elements/);
await throwsMatching(() => missing.or(page.getByText('Row 11')).tap({ timeout: 100 }),
                     /getByTestId\('missing'\): no element matches\..*; getByText\('Row 11'\): no element matches\. Similar: e\d+ button "Row 1"/);
await throwsMatching(() => toggle.or('Row 1'), /or takes a locator, not 'Row 1'/);
await throwsMatching(() => toggle.or(), /or takes a locator/);

await throwsMatching(() => toggle.hover(), /A locator has no hover\. It has: .*tap/);
await throwsMatching(() => toggle.getByText('x').click({ timeout: 100 }), /nothing is inside e\d+ switch "A toggle".*app\.ref\(/);
await throwsMatching(() => toggle.filter({ hasNot: toggle }), /filter takes hasText/);
await throwsMatching(() => toggle.screenshot({ path: 'a.png', clip: {} }), /screenshot of a locator takes/);
await throwsMatching(() => page.locator('div > a'), /no CSS.*getByRole/);
await throwsMatching(() => page.snapshot().includes('x'), /gives a promise.*\(await app\.snapshot\(…\)\)\.includes/);
await throwsMatching(() => expect(page.snapshot()).toContain('x'), /got a promise from app\.snapshot\(\)/);
let looks = 0;
await expect.poll(() => ++looks, { intervals: [10, 20], timeout: 1000 }).toBeGreaterThan(3);
await expect.poll(async () => ({ on: await toggle.isChecked() })).toEqual({ on: true });
await expect.poll(() => ++looks).not.toBeLessThan(8);
await throwsMatching(() => expect.poll(() => 'busy', { timeout: 100, message: 'the upload' }).toBe('done'),
                     /the upload\nexpect\.poll\(…\)\.toBe\(\) failed after 100 ms\n  expected: "done"\n  received: busy/);
const start = Date.now();
await throwsMatching(() => expect.poll(() => 1, { timeout: 300, intervals: [100, 5000] }).toBe(2), /after 300 ms/);
await throwsMatching(() => expect.poll(() => page.waitForTimeout(600), { timeout: 300 }).toBe(2), /after 300 ms/);
expect(Date.now() - start).toBeLessThan(2000);
await throwsMatching(() => expect.poll(() => 'busy', { timeout: 200 }).not.toMatch(/busy/g), /not a string matching/);
looks = 0;
await throwsMatching(() => expect.poll(() => {
  looks++;
  throw new Error('broken');
}).toBe(1), /broken/);
expect(looks).toBe(1);
await throwsMatching(() => expect.poll(toggle), /expect\.poll takes a function/);
await throwsMatching(() => expect.poll(() => toggle).toBeVisible(), /expect\.poll\(…\) has no toBeVisible\. It has: toBe,/);

// a regular expression with /g goes on from its last match: each look has to start anew
await throwsMatching(() => expect(toggle).not.toHaveText(/toggle/g, { timeout: 200 }), /not text \/toggle\/g/);
await expect(page.getByText(/^Row \d/g)).toHaveCount(await page.getByText(/^Row \d/).count());
await expect(page.getByTestId(/crement/g)).toHaveCount(2);

await throwsMatching(() => web.click('#save'), /web has no click\. Use app\.getByRole/);
await throwsMatching(() => expect(toggle).toBeGone(), /has no toBeGone\. It has: toBeVisible/);
await throwsMatching(() => page.screenshot({ path: 'screen.txt' }), /has to end in \.png/);
const soon = { timeout: 100 };
const row = /Of that role: e\d+ button "Count: 0, Decrement" value="0" #Decrement, .*e\d+ button "Row 1"/;
await throwsMatching(() => expect(page.getByRole('button')).not.toBeVisible(soon), /received: \d+ elements:(\n  - e\d+ button.*){4}\n  … and \d+ more$/);
await throwsMatching(() => expect(page.getByRole('button')).toHaveCount(0, soon), /received: \d+:\n  - e\d+ button/);
await throwsMatching(() => expect(page.getByTestId('missing')).not.toBeDisabled(soon), /received: no element matches\. .* With an identifier: e\d+ button .*#Decrement/);
await throwsMatching(() => expect(page.getByText('Row 11')).toBeVisible(soon), /received: no element matches\. Similar: e\d+ button "Row 1"/);
await throwsMatching(() => page.getByRole('button', { name: 'Zzyzx' }).tap(soon), row);
await throwsMatching(() => page.getByRole('button', { name: 'Zzyzx' }).waitFor(soon), row);
await throwsMatching(() => page.getByRole('slider').tap(soon), /no element matches\. There is: e\d+ heading/);
await throwsMatching(() => toggle.waitFor({ state: 'hidden', ...soon }), /to be hidden: e\d+ switch "A toggle".* is there$/);
await expect(page.getByTestId('missing')).not.toBeVisible();
await throwsMatching(() => page.getByTestId('missing').isDisabled({ timeout: 100 }), /after 100 ms/);
await throwsMatching(() => toggle.tap({ timeout: '1000' }), /a timeout is a number of ms, not "1000"/);
await throwsMatching(() => page.setDefaultTimeout(), /a timeout is a number of ms/);
await throwsMatching(() => expect(toggle).toHaveCount('1', { timeout: 100 }), /expected: "1" elements/);
await throwsMatching(() => page.tap('A toggle'), /takes points on the screen, not "A toggle"/);
await throwsMatching(() => page.swipe(200, 600), /takes points on the screen/);
const dark = async () => objc.send(objc.send(objc.send('UIScreen', 'mainScreen'), 'traitCollection'), 'userInterfaceStyle') === 2;
await page.emulateMedia({ colorScheme: 'dark' });
expect(await dark()).toBe(true);
await page.emulateMedia({ colorScheme: null });
expect(await dark()).toBe(false);
for (const media of [undefined, {}, { colorScheme: 'blue' }, { colorScheme: 'dark', media: 'print' }]) {
  await throwsMatching(() => page.emulateMedia(media), /emulateMedia takes/);
}
for (const settings of ['appearance=dark', null, undefined, {}]) {
  await throwsMatching(() => page.set(settings), /takes the settings and their values/);
}
expect({ a: 1, b: [NaN, { c: undefined }] }).toEqual({ b: [NaN, {}], a: 1 });
for (const [a, b] of [[{ a: 1 }, { a: 1, b: 2 }], [[1, 2], [2, 1]], [[], {}], [null, {}], [NaN, null], [new Date(1), new Date(2)], ['1', 1]]) {
  expect(a).not.toEqual(b);
}
return 'all steps passed';
