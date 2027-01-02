// check: app=WebTest
// check: covers=src/sim/shims/app/script/ax.m
// What WebKit says about a field of a form is on the screen, and the page under it can be used all the time.
await web.waitFor('h1');
await web.evaluate(() => {
  document.body.innerHTML = '<form><input aria-label=Name required><input aria-label=Day type=date required><button>Book</button></form>';
  document.querySelector('form').addEventListener('submit', e => { e.preventDefault(); document.title = 'sent'; });
});
const message = app.getByText('Fill out this field'), book = app.getByRole('button', { name: 'Book' });
await book.tap();
await expect(message).toBeVisible();
await expect(app.getByLabel('Name')).toBeFocused();
await app.getByLabel('Name').fill('Ann');
await expect(message).toHaveCount(0);
await book.tap();
await expect(message).toBeVisible();
await app.getByLabel('Day').fill('2027-03-14');
await expect(message).toHaveCount(0);
await book.tap();
await expect.poll(() => web.title()).toBe('sent');

// also over a page in a sheet, which hides what is behind it
await web.evaluate(() => { document.querySelector('input').value = ''; });
const send = objc.send, make = name => send(send(name, 'alloc'), 'init');
const window = send(send('UIApplication', 'sharedApplication'), 'keyWindow'), page = send(window, 'rootViewController'), root = make('UIViewController');
send(window, 'setRootViewController:', root);
const behind = make('UILabel');
send(behind, 'setText:', 'Behind');
send(behind, 'setFrame:', { x: 20, y: 20, width: 200, height: 30 });
send(send(root, 'view'), 'addSubview:', behind);
await expect(app.getByText('Behind')).toBeVisible();
send(root, 'presentViewController:animated:completion:', page, false, null);
await book.tap();
await expect(message).toBeVisible();
await expect(app.getByLabel('Name')).toBeFocused();
await expect(app.getByText('Behind')).toHaveCount(0);
