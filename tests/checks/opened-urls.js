// check: app=NetTest
// check: covers=src/sim/shims/app/system/links.m,src/script/js/system.js,src/script/js/network.js
// What the app opens in other apps, to be read and waited for.
const open = (url, seconds) => objc.send('Net', 'open:after:', url, seconds);
expect(app.openedURLs()).toEqual([]);
open('tel:123', 0.5);
expect((await app.waitForOpenedURL()).opened).toBe(false);   // nothing takes it, as in the Simulator
await app.getByRole('link', { name: 'Privacy' }).tap();
const privacy = await app.waitForOpenedURL('https://example.com/*');   // opened before the call
expect(privacy.url).toBe('https://example.com/privacy');
expect(privacy.opened).toBe(true);
let error;
await app.waitForOpenedURL(/privacy/, { timeout: 200 }).catch(e => error = e);
expect(error.message).toContain('Opened so far, each given once: tel:123, https://example.com/privacy');
expect(app.openedURLs('https:**').length).toBe(1);
expect(app.openedURLs(/^\w+:/g).length).toBe(2);
