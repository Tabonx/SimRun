// check: app=SUI args="-feed YES" timeout=180 slow
// check: covers=src/script/js/locator.js
// scrollToEnd goes to the end as a finger would: every row of a lazy list appears, however busy the main thread is, and
// what loads on the way is scrolled too.
let busy = true;
const work = (async () => {
  while (busy) {
    objc.send('NSThread', 'sleepForTimeInterval:', 0.06);
    await sleep(1);
  }
})();
if (!await app.scrollToEnd({ timeout: 40000 })) {
  throw new Error('the end was not reached');
}
busy = false;
await work;
await expect(app.getByText('Item 119', { exact: true })).toBeVisible();
await expect(app.getByText('Seen 120', { exact: true })).toBeVisible();

await app.getByText('Card 1', { exact: true }).scrollToEnd({ edge: 'right' });
await expect(app.getByText('Card 19', { exact: true })).toBeVisible();
await expect(app.getByText('Item 119', { exact: true })).toBeVisible();

await app.scrollToEnd({ edge: 'top' });
await expect(app.getByText('Item 0', { exact: true })).toBeVisible();

const error = await app.scrollToEnd({ edge: 'end' }).catch(e => e.message);
if (!/edge is "top"/.test(error)) {
  throw new Error(`an edge there is no such thing as: ${error}`);
}
const below = '(it scrolls on below, past what is listed: app.scrollTo(locator) gets there)';
const above = '(it scrolls on above, past what is listed: app.scrollTo(locator, { edge: "top" }) gets there)';
const hints = async options => (await app.snapshot(options)).match(/\(it scrolls on .*/g);
expect(await hints({ all: true })).toEqual([below]);
await app.scrollTo(app.getByText('Item 60', { exact: true }));
expect(await hints()).toEqual([below, above]);
await expect(app.getByText('Item 60', { exact: true })).toBeVisible();
const missing = await app.scrollTo(app.getByText('Item 5', { exact: true })).catch(e => e.message);
expect(missing).toContain('isn\'t on the way to the end. { edge: "top" } looks above');
return 'every row was seen';
