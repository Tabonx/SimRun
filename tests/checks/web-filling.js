// check: app=WebTest
// check: covers=src/script/js/webpage.js,src/script/js/snapshot.js,src/script/web.m
// A snapshot waits for a page that is still empty, as before a framework has filled it, but not for long and not again.
await web.waitFor('h1');
const fill = (html, ms = 0) => web.evaluate((html, ms) => {
  const show = () => { document.body.innerHTML = html; };
  ms ? setTimeout(show, ms) : show();
}, html, ms);
const took = async () => {
  const start = Date.now();
  const snapshot = await app.snapshot();
  return { snapshot, ms: Date.now() - start };
};
await fill('<div id=app></div>');
const first = await took(), second = await took();
expect(first.ms).toBeLessThan(5000);
expect(second.ms).toBeLessThan(1000);
expect(first.ms).toBeGreaterThan(1500);

// the next page is another one
await web.evaluate(() => { location = URL.createObjectURL(new Blob(['<body></body>'], { type: 'text/html' })); });
await expect.poll(() => web.url()).toContain('blob:');
await fill('<h1>Filled</h1>', 700);
expect((await took()).snapshot).toContain('heading "Filled"');

for (const ms of [700, 1500]) {
  await fill('<p>Text</p>');
  await app.snapshot();
  await fill('<svg style="display: none"></svg>');
  await fill('<h1>Filled</h1>', ms);
  expect((await took()).snapshot).toContain('heading "Filled"');
}

await fill('<p>Text</p>');
await app.snapshot();
await fill('<svg width=100 height=100><circle r=50 /></svg>');
expect((await took()).ms).toBeLessThan(1000);

await fill('<div id=app></div>');
const start = Date.now();
expect(await app.getByRole('heading').isVisible()).toBe(false);
expect(Date.now() - start).toBeLessThan(1000);

// one that can't be seen isn't waited for
const view = ['keyWindow', 'rootViewController', 'web'].reduce((o, name) => objc.send(o, name), objc.send('UIApplication', 'sharedApplication'));
const aside = async frame => {
  await fill('<p>Text</p>');
  await app.snapshot();
  await fill('<div id=app></div>');
  objc.send(view, 'setFrame:', frame);
  expect((await took()).ms).toBeLessThan(1000);
};
await aside({ x: 0, y: 0, width: 0, height: 0 });
await aside({ x: 2000, y: 0, width: 300, height: 300 });
objc.send(view, 'setFrame:', { x: 0, y: 0, width: 390, height: 800 });

// one that loads itself again and again is empty for a moment each time
await web.evaluate(() => {
  const again = `<body><script>setTimeout(() => {
    const own = document.documentElement.outerHTML;
    location = URL.createObjectURL(new Blob([own], { type: 'text/html' }));
  }, 500)</` + 'script></body>';
  location = URL.createObjectURL(new Blob([again], { type: 'text/html' }));
});
await sleep(300);
const { ms } = await took();
expect(ms).toBeGreaterThan(1500);
expect(ms).toBeLessThan(10000);
