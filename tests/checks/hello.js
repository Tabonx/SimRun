// check: app=Hello
// check: covers=tools/try,tests/check.py
// The smallest UIKit app: a tap reaches a button and changes a label.
await expect(app.getByText('Hello from the iOS Simulator runtime')).toBeVisible();
await app.getByRole('button', { name: 'Tap me' }).tap();
await expect(app.getByText('Tapped at')).toBeVisible();

let thrown;
try {
  objc.send(objc.send('NSArray', 'array'), 'objectAtIndex:', 0);
} catch (e) {
  thrown = e.message;
}
expect(thrown).toContain('beyond bounds');
expect(objc.send(objc.send('NSNumber', 'numberWithChar:', 42), 'charValue')).toBe(42);
