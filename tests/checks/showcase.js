// check: app=Showcase min=26.0 timeout=180
// check: covers=src/script/,src/sim/shims/app/script/,src/sim/shims/camera/,src/sim/shims/app/camera/,src/sim/shims/app/audio/
// showcase.js — drives Showcase through `skyroom eval`, checking the scripting API on the way; exits 1 at the first
// step that fails. Start from Showcase's home page, freshly launched:
//
//   skyroom run build/apps/Showcase.app &
//   skyroom eval Showcase -f tests/checks/showcase.js   (or: make check CHECK=showcase)

const step = async (name, f) => {
  const t = Date.now();
  await f();
  console.log(`ok  ${name} (${Date.now() - t} ms)`);
};
// f must throw an error whose message matches re
const throwsMatching = async (f, re) => {
  try {
    await f();
  } catch (e) {
    if (re.test(e.message)) {
      return;
    }
    throw e;
  }
  throw new Error(`expected an error matching ${re}`);
};
const back = () => app.getByTestId('BackButton').tap();

await step('home page snapshot', async () => {
  await expect(app.getByRole('heading', { name: 'Showcase' })).toBeVisible();
  const s = await app.snapshot();
  if (!/^navigationBar:/.test(s) || !s.includes('button "Keyboard')) {
    throw new Error(`unexpected snapshot:\n${s}`);
  }
});

await step('open a page', async () => {
  await app.getByRole('button', { name: 'Keyboard' }).tap();
  await expect(app.getByRole('heading', { name: 'Keyboard' })).toBeVisible();
  await expect(app.getByRole('button', { name: 'Multi-Touch' })).toHaveCount(0);   // the home page is gone
});

await step('fill a text field', async () => {
  await app.getByRole('textbox').fill('hello from a test');
  await expect(app.getByRole('textbox')).toHaveValue('hello from a test');
  await expect(app.getByText('4 words')).toBeVisible();
  await app.getByRole('textbox').fill('replaced');
  await expect(app.getByText('1 words')).toBeVisible();
});

await step('tap a button, then its keyboard shortcut', async () => {
  await app.getByRole('button', { name: 'Jump', exact: true }).tap();
  await expect(app.getByRole('text', { name: '1', exact: true })).toBeVisible();
  await app.press('Meta+j');
  await expect(app.getByRole('text', { name: '2', exact: true })).toBeVisible();
});

await step('errors: strict, near matches, timeouts', async () => {
  await throwsMatching(() => app.getByRole('image').tap({ timeout: 500 }), /matches \d+ elements/);
  await throwsMatching(() => app.getByRole('button', { name: 'Jmp' }).tap({ timeout: 500 }), /Similar: e\d+ button "Jump"/);
  await throwsMatching(() => expect(app.getByText('Nope')).toBeVisible({ timeout: 300 }), /received: no element/);
  await throwsMatching(() => app.getByRole('nope'), /there is no role/);
});

await step('go back', async () => {
  await back();
  await expect(app.getByRole('heading', { name: 'Showcase' })).toBeVisible();
});

await step('tap a button that is off screen (scrolls it into view)', async () => {
  await throwsMatching(() => app.getByRole('button', { name: 'Zzyzx' }).tap({ timeout: 300 }), /Of that role: e\d+ button .* and \d+ more, see app\.snapshot\({ all: true }\)$/);
  await throwsMatching(() => app.getByTestId('zzyzx').tap({ timeout: 300 }), /There is: e\d+ heading "Showcase"/);
  await throwsMatching(() => expect(app.getByRole('button').last()).toBeVisible({ timeout: 300 }), /received: e\d+ button ".*" offscreen$/);
  await app.getByRole('button', { name: 'Network' }).tap();
  await expect(app.getByRole('button', { name: 'Run All Requests' })).toBeVisible();
  await back();
});

await step('refs from a snapshot', async () => {
  const ref = (await app.snapshot({ all: true })).match(/(e\d+) button "Keyboard/)[1];
  await app.ref(ref).tap();
  await expect(app.getByRole('textbox')).toBeVisible();
  await back();
  await expect(app.ref(ref)).toBeVisible();   // the same element, still under the same ref
});

return 'all steps passed';
