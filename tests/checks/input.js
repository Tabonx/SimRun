// check: app=RepeatTest args=https://example.com/answer
// check: covers=src/sim/shims/app/hid/,src/sim/shims/app/backboard/,src/script/,src/sim/shims/app/script/
// check: covers=include/protocol.h
const button = name => app.getByRole('button', { name, exact: true });
const finished = () => app.getByText('frames').isVisible();

let returnedMidAnimation = false;
for (let i = 0; i < 10 && !returnedMidAnimation; i++) {
  await button('Race').tap();
  returnedMidAnimation = !await finished();
  expect(await app.waitForIdle({ timeout: 20000 })).toBe(true);
  expect(await finished()).toBe(true);
}
expect(returnedMidAnimation).toBe(true);
await button('Tell the time').click();
expect(await app.getByText(/\d{4}-\d\d-\d\d/).isVisible()).toBe(true);

app.route('**/answer', async route => {
  await sleep(300);
  await route.fulfill({ body: 'done' });
});
await button('Fetch').tap();
expect(await app.getByTestId('response').text()).toBe('200 done');
