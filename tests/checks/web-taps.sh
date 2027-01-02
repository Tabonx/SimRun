#!/bin/zsh -f
# check: timeout=240 covers=src/sim/shims/app/script/webtap.m,src/sim/shims/app/script/ui.m,src/script/js/core.js
# A page gets a click for each of a script's taps, however fast they follow one another, and a double tap when the script makes one.
trap "skyroom quit WebTest -p $PROFILE" EXIT
for clock in "" jump; do
  skyroom run --detach -p $PROFILE ${clock:+--clock=$clock} $APPS/WebTest.app || exit 1
  { echo "const ownClock = '$clock';"; cat; } <<'JS' | skyroom eval WebTest -p $PROFILE --timeout 120 || { echo "FAIL --clock ${clock:-none}"; exit 1; }
await web.waitFor('h1');
let loads = 0;
const load = async viewport => {
  await web.evaluate((viewport, loads) => {
    const html = viewport + `<body style="font-size: 30px"><h1>Taps</h1><button>Plus</button><p>Text</p><input aria-label=Field><div>Busy</div><p><button id=ask>Ask</button></p>
      <script>
        window.loads = ${loads};
        window.clicks = window.doubles = 0;
        window.handler = 4000;
        ask.onclick = () => { window.answer = confirm('Sure?'); };
        document.querySelector('button').onclick = () => clicks++;
        document.querySelector('button').ondblclick = () => doubles++;
        document.querySelector('div').onclick = () => {
          clicks++;
          for (const start = Date.now(); Date.now() - start < handler;);
        };
      </` + 'script>';
    location = URL.createObjectURL(new Blob([html], { type: 'text/html' }));
  }, viewport, ++loads);
  await expect.poll(() => web.evaluate(() => window.loads).catch(() => 0)).toBe(loads);   // the page before looks the same
  await app.getByRole('heading', { name: 'Taps' }).waitFor();
};
const wide = '<meta name=viewport content="width=device-width">';
for (const viewport of [wide, '']) {   // without it WebKit waits for a second tap
  await load(viewport);
  const plus = app.getByRole('button', { name: 'Plus' });
  for (let i = 1; i <= 10; i++) {
    await plus.tap();
    expect(await web.evaluate(() => clicks)).toBe(i);
  }
  await app.getByText('Text').tap();   // that gets no click
  await app.getByLabel('Field').fill('a', { timeout: 5000 });
  await app.getByRole('button', { name: 'Ask' }).tap();   // the page is stopped until the app has the answer
  await app.getByRole('button', { name: 'Yes' }).tap();
  await plus.tap();
  expect(await web.evaluate(() => [answer, clicks])).toEqual([true, 11]);
}
for (const viewport of [wide, '']) {
  await load(viewport);
  const { frame: f } = await app.getByRole('button', { name: 'Plus' }).info(), middle = [f.x + f.width / 2, f.y + f.height / 2];
  await app.tap(...middle, { settle: false });
  await app.tap(...middle, { settle: false });
  await expect.poll(() => web.evaluate(() => doubles)).toBe(1);
}

await load('');
const busy = app.getByText('Busy'), start = Date.now();
await busy.tap();
expect(Date.now() - start).toBeLessThan(3000);

// the page takes its time for each click
for (const [viewport, ms, taps] of [[wide, 700, 8], ['', 1300, 5]]) {
  await load(viewport);
  await web.evaluate(ms => { handler = ms; }, ms);
  const { frame: b } = await busy.info();
  for (let i = 0; i < taps; i++) {
    await app.tap(b.x + 20, b.y + b.height / 2);
  }
  await expect.poll(() => web.evaluate(() => clicks), { timeout: 10000 }).toBe(taps);
}

if (ownClock) {   // the wait for a page ends with the pace of the clock, and there is none on another
  for (const change of [() => app.clock.pause(), () => app.clock.resume(20)]) {
    await load(wide);
    const tap = busy.tap();
    await sleep(300);
    change();
    await tap;
    await web.evaluate(() => { handler = 700; });
    for (let i = 0; i < 4; i++) {
      await busy.tap();
    }
    app.clock.resume();
  }
}
JS
  skyroom quit WebTest -p $PROFILE
done
