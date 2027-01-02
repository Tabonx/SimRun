// check: app=Hello
// check: covers=src/sim/shims/app/script/ax.m,src/script/js/locator.js
// `getByTestId` finds the only element in a view by the view's identifier, as XCUITest does, where React Native puts a text's `testID`.
// With more in the view, it finds the view.
const scene = objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'connectedScenes'), 'anyObject');
const page = objc.send(objc.send(objc.send(objc.send(scene, 'windows'), 'firstObject'), 'rootViewController'), 'view');
let y = 0;
const view = (type, id, ...inside) => {
  const made = objc.send(type, 'new');
  objc.send(made, 'setFrame:', { x: 0, y: 0, width: 200, height: 20 });
  objc.send(made, 'setAccessibilityIdentifier:', id);
  inside.forEach((v, i) => {
    objc.send(v, 'setFrame:', { x: 0, y: 20 * i, width: 200, height: 20 });
    objc.send(made, 'addSubview:', v);
  });
  return made;
};
const label = (text, id) => {
  const made = view('UILabel', id);
  objc.send(made, 'setText:', text);
  return made;
};
const show = (...views) => views.forEach(v => {
  objc.send(v, 'setFrame:', { x: 20, y: 100 + 50 * y++, width: 200, height: 40 });
  objc.send(page, 'addSubview:', v);
});

const spoken = (to, text, id, ...inside) => {
  const made = objc.send(objc.send('UIAccessibilityElement', 'alloc'), 'initWithAccessibilityContainer:', to);
  objc.send(made, 'setIsAccessibilityElement:', Boolean(text));
  objc.send(made, 'setAccessibilityLabel:', text);
  objc.send(made, 'setAccessibilityIdentifier:', id);
  objc.send(made, 'setAccessibilityFrame:', { x: 20, y: 60, width: 200, height: 20 });
  if (inside.length) {
    objc.send(made, 'setAccessibilityElements:', inside);
  }
  return made;
};
const paragraph = view('UIView', 'paragraph');
objc.send(paragraph, 'setAccessibilityElements:', [spoken(paragraph, 'Drawn', null)]);
const canvas = view('UIView', null);   // as Flutter does it: what has the identifier is beside what is in it
objc.send(canvas, 'setAccessibilityElements:', [spoken(canvas, null, null, spoken(canvas, null, 'pay'), spoken(canvas, 'Pay', null)),
  spoken(canvas, null, null, view('UIScrollView', 'rows'), spoken(canvas, 'Jam', null)), spoken(canvas, null, null, spoken(canvas, null, 'cart'), spoken(canvas, 'Apples', null), spoken(canvas, 'Pears', null))]);
const empty = view('UIView', null);
objc.send(empty, 'setAccessibilityElements:', [objc.send(objc.send('Chart', 'alloc'), 'initWithAccessibilityContainer:', empty)]);
const menu = view('UIView', 'menu', label('Soup', null), label('Cake', null));
objc.send(menu, 'setAccessibilityContainerType:', 2);   // a list
show(view('Board', 'board'), paragraph, canvas, empty, menu, view('UIView', 'outer', view('UIView', 'inner', label('Nested', null))), view('UIView', 'around', label('Named', 'own')),
  view('UIView', 'both', label('One', null), label('Two', null)), view('UIScrollView', 'scroll', label('Row', null)), view('UIView', 'list', view('UIScrollView', null, label('Only row', null))), view('UIView', 'same', label('Wrapped', null)), label('Itself', 'same'),
  view('UIView', 'same', label('Three', null), label('Four', null)));
for (const [i, v] of [view('UIView', 'flat'), label('Five', null), label('Six', null)].entries()) {   // as React Native flattens a <View testID>
  objc.send(v, 'setFrame:', { x: 20, y: 100 + 50 * y + 10 * i, width: 200, height: i ? 10 : 30 });
  objc.send(page, 'addSubview:', v);
}

await expect(app.getByTestId('paragraph')).toHaveText('Drawn');
await expect(app.getByTestId('inner')).toHaveText('Nested');
await expect(app.getByTestId('own')).toHaveText('Named');
await expect(app.getByTestId('same')).toHaveText('Itself');   // one of its own comes first
await expect(app.getByTestId(/^(inner|own)$/)).toHaveCount(2);
await expect(app.getByTestId('pay')).toHaveText('Pay');

for (const [id, text] of Object.entries({ outer: 'Nested', around: 'Named', both: 'One Two', scroll: 'Row', list: 'Only row', cart: 'Apples Pears', rows: 'Jam', menu: 'Soup Cake', flat: 'Five Six' })) {
  await expect(app.getByTestId(id)).toHaveText(text);
  await expect(app.getByTestId(id)).toBeVisible();
}
await expect(app.getByTestId(/^(own|both)$/)).toHaveText('Named');   // an element comes first here too
await expect(app.getByTestId(/^(inner|outer)$/)).toHaveText('Nested');
await expect(app.getByTestId(/^(both|menu)$/)).toHaveCount(2);
await expect(app.getByTestId('flat').getByText('Three')).toHaveCount(0);
await expect(app.getByTestId('outer').getByTestId('inner')).toHaveText('Nested');
await expect(app.getByTestId('inner').getByTestId('outer')).toHaveCount(0);
await expect(app.getByTestId('both').getByText('Two')).toBeVisible();
await expect(app.getByTestId('both').getByText('Three')).toHaveCount(0);
await expect(app.getByRole('list').getByText('Cake')).toBeVisible();
expect((await app.getByTestId('cart').info()).frame.width).toBe(200);
const byRef = app.ref((await app.getByTestId('both').info()).ref);
await expect(byRef).toHaveText('One Two');
await expect(byRef.getByText('Two')).toBeVisible();
const sponge = await app.getByTestId('board').getByText('Sponge').info();   // made anew for each look, with the same ref
expect((await app.getByTestId('board').getByText('Sponge').info()).ref).toBe(sponge.ref);
await expect(app.ref(sponge.ref)).toHaveText('Sponge');
const why = await app.getByTestId('both').tap().catch(error => error.message);
expect(why).toMatch(/e\d+ view #both is what other elements are in: act on one of them, such as getByTestId\('both'\)\.getByRole\('text', \{ name: 'One' \}\)/);

const snapshot = await app.snapshot();
expect(snapshot).toMatch(/"Drawn" #paragraph\n/);
expect(snapshot).not.toMatch(/#both|#cart|#menu|#rows|view/);
