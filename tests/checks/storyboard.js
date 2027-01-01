// check: app=StoryboardTest timeout=120
// check: covers=src/sim/shims/app/scenes/,src/sim/shims/app/script/ax,src/script/js/locator.js
// storyboard.js — an app from before scenes, with an alert in a window of UIKit and with a window of its own.

const button = name => app.getByRole('button', { name, exact: true });
const status = text => expect(app.getByTestId('Status')).toHaveText(text);
const behind = async what => {
  const error = await app.getByTestId('Status').tap({ timeout: 300 }).catch(e => e.message);
  expect(error).toContain(`behind an open ${what}`);
};

await status('ready');

for (const choice of ['Go', 'Cancel']) {
  await button('Alert view').tap();
  await expect(app.getByText('Old message')).toBeVisible();
  await expect(app.getByTestId('Status')).toHaveCount(0);
  await behind('dialog');
  await button(choice).tap();
  await status(`alert view: ${choice}`);
}

await button('Window').tap();
expect(await app.snapshot()).toMatch(/^e\d+ button "Close window"$/);
await behind('window');
await button('Close window').tap();
await status('window closed');
