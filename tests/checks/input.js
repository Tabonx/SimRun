// check: app=RepeatTest args=https://example.com/answer alone
const button = name => app.getByRole('button', { name, exact: true });
const finished = () => app.getByText('frames').isVisible();

await button('Race').tap();
await button('Tell the time').click();
expect(await app.getByText(/\d{4}-\d\d-\d\d/).isVisible()).toBe(true);
expect(await finished()).toBe(false);
expect(await app.waitForIdle()).toBe(true);
expect(await finished()).toBe(true);

app.route('**/answer', async route => {
  await sleep(300);
  await route.fulfill({ body: 'done' });
});
await button('Fetch').tap();
expect(await app.getByTestId('response').text()).toBe('200 done');
