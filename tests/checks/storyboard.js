// check: app=StoryboardTest timeout=120
// check: covers=src/sim/shims/app/scenes/,src/sim/shims/app/script/ax
// storyboard.js — an app from before scenes, with an alert in a window of UIKit and with a window of its own.

const button = name => app.getByRole('button', { name, exact: true });
const status = text => expect(app.getByTestId('Status')).toHaveText(text);

await status('ready');

for (const choice of ['Go', 'Cancel']) {
  await button('Alert view').tap();
  await expect(app.getByText('Old message')).toBeVisible();
  await button(choice).tap();
  await status(`alert view: ${choice}`);
}

await button('Window').tap();
await button('Close window').tap();
await status('window closed');
