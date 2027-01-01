#!/bin/zsh -f
# check: covers=src/script/web.m,src/script/clock.m
# On a manual clock a snapshot has a web page as it is now, whatever the script did before, and takes little of the app's time for it.
trap "skyroom quit WebTest -p $PROFILE" EXIT
skyroom run --detach -p $PROFILE --clock manual $APPS/WebTest.app || exit 1
skyroom eval WebTest -p $PROFILE <<JS
await web.waitFor('h1');
let changes = 0;
const look = async () => {
  const text = 'Change ' + ++changes;
  await web.evaluate(text => { document.querySelector('h1').textContent = text; }, text);
  const before = app.clock.now();
  expect(await app.snapshot()).toContain('heading "' + text + '"');
  expect(app.clock.now() - before).toBeLessThan(500);
};
await look();
await look();
await web.evaluate(() => { document.body.insertAdjacentHTML('beforeend', '<button>Go</button>'); });
for (let i = 0; i < 3; i++) {
  await app.getByRole('button').tap();
  await look();
  await app.screenshot({ path: '$TMP/screen.png' });
  await look();
  await sleep(500);
  await look();
}
await web.evaluate(() => { location = URL.createObjectURL(new Blob(['<h1>Next page</h1>'], { type: 'text/html' })); });
await expect.poll(() => web.url()).toContain('blob:');
await look();
JS
