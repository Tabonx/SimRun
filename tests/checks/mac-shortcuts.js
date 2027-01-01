// check: app=MacTest any-runtime macos
// check: covers=src/mac/shortcuts.m,src/mac/input.m,src/mac/leave.m,tests/apps/mactest/
// A shortcut that the app registers for wherever the user is comes only from a script (mac-hidden.sh: macOS doesn't hear of it).

const probe = (method, ...args) => objc.send('Probe', method, ...args);
const did = app.getByTestId('did');
const [A, B, K, F5] = [0x00, 0x0b, 0x28, 0x60], command = 1 << 8, option = 1 << 11;
const exists = -9878;
const press = key => app.press(key).then(() => 'pressed', String);

probe('openWindow:', 'input');
await app.waitForIdle();
expect(await press('Meta+Alt+b')).toContain('nothing in the app takes Meta+Alt+B');
expect(probe('register::', B, command | option)).toBe(0);
expect(probe('register::', B, command | option)).toBe(exists);
await app.press('Meta+Alt+b');
await expect(did).toHaveText(`pressed ${B}, released`);
expect(await press('Meta+b')).toContain('nothing in the app takes Meta+B');
expect(await press('Meta+Alt+Shift+b')).toContain('nothing in the app takes');

// before what else the app has for the key
expect(probe('register::', K, command)).toBe(0);
await app.getByRole('textbox', { name: 'Text' }).fill('');
await app.press('Meta+k');
await expect(did).toHaveText(`pressed ${K}, released`);

// not while a menu is open, and again at once after it
probe('menuBar:', true);
await app.waitForIdle();
await app.getByRole('button', { name: 'Mail' }).tap();
expect(await press('Meta+Alt+b')).toContain('nothing in the app takes Meta+Alt+B');
await app.press('Escape');
await app.press('Meta+Alt+b');
await expect(did).toHaveText(`pressed ${B}, released`);

// the app goes on while its handler waits for an answer
expect(probe('register::', A, command | option)).toBe(0);
await app.press('Meta+Alt+a');
await app.getByRole('button', { name: 'OK' }).tap();
await expect(did).toHaveText('answered');

// an app without a window, as most in the menu bar are
expect(probe('register::', F5, 0)).toBe(0);
probe('putAway::', 'MacTest', 'close');
probe('putAway::', 'Input', 'close');
await app.waitForIdle();
expect(await app.getByRole('window').count()).toBe(0);
await app.press('F5');
probe('openWindow:', 'input');
await expect(did).toHaveText(`pressed ${F5}, released`);

expect(probe('unregister:', B)).toBe(0);
expect(await press('Meta+Alt+b')).toContain('nothing in the app takes Meta+Alt+B');

// recorded in the app: the key that does it is none yet, nor is its release
probe('record');
await app.press('Meta+Alt+b');
await app.waitForIdle();
await expect(did).toHaveText(`pressed ${F5}, released`);
await app.press('Meta+Alt+b');
await expect(did).toHaveText(`pressed ${B}, released`);
