// check: app=Hello
// The smallest UIKit app: a tap reaches a button and changes a label.
await expect(app.getByText('Hello from the iOS Simulator runtime')).toBeVisible();
await app.getByRole('button', { name: 'Tap me' }).tap();
await expect(app.getByText('Tapped at')).toBeVisible();
