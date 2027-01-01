// check: app=Hello
// check: covers=src/sim/shims/app/script/ax.m,src/script/js/locator.js
// `getByTestId` finds the only element in a view by the view's identifier, as XCUITest does, where React Native puts a text's `testID`.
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

const paragraph = view('UIView', 'paragraph'), text = objc.send(objc.send('UIAccessibilityElement', 'alloc'), 'initWithAccessibilityContainer:', paragraph);
objc.send(text, 'setAccessibilityLabel:', 'Drawn');
objc.send(text, 'setAccessibilityFrame:', { x: 20, y: 60, width: 200, height: 20 });
objc.send(paragraph, 'setAccessibilityElements:', [text]);
show(paragraph, view('UIView', 'outer', view('UIView', 'inner', label('Nested', null))), view('UIView', 'around', label('Named', 'own')),
  view('UIView', 'both', label('One', null), label('Two', null)), view('UIScrollView', 'scroll', label('Row', null)), view('UIView', 'list', view('UIScrollView', null, label('Only row', null))), view('UIView', 'same', label('Wrapped', null)), label('Itself', 'same'));

await expect(app.getByTestId('paragraph')).toHaveText('Drawn');
await expect(app.getByTestId('inner')).toHaveText('Nested');
await expect(app.getByTestId('own')).toHaveText('Named');
await expect(app.getByTestId('same')).toHaveText('Itself');   // one of its own comes first
await expect(app.getByTestId(/^(inner|own)$/)).toHaveCount(2);
for (const id of ['outer', 'around', 'both', 'scroll', 'list']) {
  await expect(app.getByTestId(id)).toHaveCount(0);
}
expect(await app.snapshot()).toMatch(/"Drawn" #paragraph\n/);
