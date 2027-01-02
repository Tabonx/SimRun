// check: app=Hello
// check: covers=src/script/js/core.js,src/sim/shims/app/script/ui.m,src/sim/shims/app/script/axtap.m
// What UIKit gives no touch to isn't what a finger scrolls, and a card that sticks out of its scroll view takes no tap there.
// A list that is turned upside down, as a chat's, goes on at the other end.
const scene = objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'connectedScenes'), 'anyObject');
const page = objc.send(objc.send(objc.send(objc.send(scene, 'windows'), 'firstObject'), 'rootViewController'), 'view');
const add = (type, to, x, y, width, height) => {
  const view = objc.send(type, 'new');
  objc.send(view, 'setFrame:', { x, y, width, height });
  objc.send(to, 'addSubview:', view);
  return view;
};

const cards = add('UIScrollView', page, 20, 100, 200, 60), card = add('UIButton', cards, 200, 0, 120, 60);
objc.send(cards, 'setClipsToBounds:', false);
objc.send(cards, 'setContentSize:', { width: 400, height: 60 });
objc.send(card, 'setTitle:forState:', 'Card', 0);
objc.send(card, 'addTarget:action:forControlEvents:', card, 'removeFromSuperview', 1 << 6);
await app.getByRole('button', { name: 'Card' }).tap();
await expect(app.getByRole('button', { name: 'Card' })).toHaveCount(0);

const { width, height } = app.screen();
const list = add('UIScrollView', page, 0, 0, width, height), preview = add('UITextView', list, 0, 0, width, height);
objc.send(list, 'setContentSize:', { width, height: 3 * height });
objc.send(preview, 'setUserInteractionEnabled:', false);
objc.send(preview, 'setText:', 'A long text\n'.repeat(200));
await app.waitForIdle();
const before = objc.send(preview, 'contentOffset').y;
expect(await app.scrollToEnd()).toBe(true);
expect(objc.send(preview, 'contentOffset').y).toBe(before);
expect(objc.send(list, 'contentOffset').y).toBeGreaterThan(height);
objc.send(list, 'removeFromSuperview');

const chat = add('UIScrollView', page, 0, 0, width, height), upsideDown = [1, 0, 0, -1, 0, 0];
objc.send(chat, 'setContentInsetAdjustmentBehavior:', 2);
objc.send(chat, 'setContentSize:', { width, height: 100 * 60 });
const say = (from, to) => {
  for (let i = from; i < to; i++) {
    const message = add('UILabel', chat, 20, 60 * i, 200, 60);
    objc.send(message, 'setText:', `Message ${i}`);
    objc.send(message, 'setTransform:', upsideDown);
  }
};
say(0, 50);
objc.send(chat, 'setTransform:', upsideDown);
expect(await app.snapshot()).toContain('(it scrolls on above, past what is listed');
say(50, 100);
expect(await app.scrollToEnd({ edge: 'top' })).toBe(true);
await expect(app.getByText('Message 99', { exact: true })).toBeVisible();
expect(await app.scrollToEnd()).toBe(true);
await expect(app.getByText('Message 0', { exact: true })).toBeVisible();
