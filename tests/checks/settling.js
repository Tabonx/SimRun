// check: app=Overlays
// check: covers=src/script/,src/sim/shims/app/script/,src/host/skyroomd/session/framecopy,src/sim/shims/app/render/
// check: covers=include/protocol.h,src/sim/simfb/simfb.m
// settling.js — what an action and a look at the screen wait for, and what they don't.

const step = async (name, f) => {
  const t = Date.now();
  await f();
  console.log(`ok  ${name} (${Date.now() - t} ms)`);
};
const button = name => app.getByRole('button', { name, exact: true });
const status = () => app.getByTestId('moving').text();

await app.scrollTo(button('Moving'));
await button('Moving').tap();

await step('a tap waits while UIKit drops touches on the element, for a colour and for a move', async () => {
  let taps = 0;
  for (const animation of ['Colour', 'Slide', 'Colour', 'Slide']) {
    await button(animation).tap();
    await button('Inside').tap();
    expect(await status()).toBe(`${++taps} taps`);
  }
});

await step('a tap at a point waits as well', async () => {
  const { x, y, width, height } = await button('Inside').boundingBox();
  await button('Colour').tap();
  await app.tap(x + width / 2, y + height / 2);
  expect(await status()).toBe('5 taps');
});

await step('an animation elsewhere holds up no tap', async () => {
  let first = false;   // whether the tap was there before the end of the animation
  for (let i = 0; i < 5 && !first; i++) {
    await button('Slide').tap();
    await button('After 150').tap();
    first = await expect(app.getByTestId('moving')).toHaveText('slid', { timeout: 3000 }).then(() => true, () => false);
  }
  expect(first).toBe(true);
});

await step('a snapshot has in it what the app shows while the highlight of a button still fades', async () => {
  for (const ms of [150, 250, 150, 250]) {
    let screen = '';
    for (let i = 0; i < 5 && !/answered after \d+ ms/.test(screen); i++) {
      if (i) {   // a busy Mac holds up the app, or only the frames of the highlight, and then the screen seems still
        console.log(`again: a snapshot missed an answer (${await status()}, asked for ${ms})`);
      }
      await button(`After ${ms}`).tap();
      screen = await app.snapshot();
      await expect(app.getByTestId('moving')).toHaveText(/^answered/);
    }
    expect(screen).toMatch(/answered after \d+ ms/);
  }
});

await step('a tap does not wait for what comes later', async () => {
  let early = false;
  for (let i = 0; i < 5 && !early; i++) {
    await button('After 250').tap();
    early = await status() === 'asking';
    await expect(app.getByTestId('moving')).toHaveText(/^answered/);
  }
  expect(early).toBe(true);
});

await step('waitForIdle goes on from the wait of a tap only to a still screen', async () => {
  let counted = false;   // a busy Mac can hold up the count for so long that the screen is still
  for (let i = 0; i < 5 && !counted; i++) {
    await button('Count').tap();
    expect(await app.waitForIdle({ resume: true, timeout: 20000 })).toBe(true);
    counted = await status() === 'counted';
    await expect(app.getByTestId('moving')).toHaveText('counted');
  }
  expect(counted).toBe(true);
});

await step('the screen is not still while a frame of it is being drawn', async () => {
  const start = Date.now();
  await button('Slow frame').tap();
  expect(await app.waitForIdle()).toBe(true);
  expect(Date.now() - start).toBeGreaterThan(1000);
});

await step('a tap on what is behind a popover waits for the app to close it', async () => {
  await button('Connect').tap();
  await expect(app.getByText('Connecting')).toBeVisible();
  await button('Inside').tap();
  expect(await status()).toBe('6 taps');
});

return 'all steps passed';
