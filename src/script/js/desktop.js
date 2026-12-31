// desktop.js — what a mouse, windows and menus add to the API, and what of a finger there isn't. Only where there is a mouse.

if (!native.ui.press) {
  return;
}
const { Locator } = internal;
const acting = ['button', 'link', 'textbox', 'searchbox', 'checkbox', 'switch', 'radio', 'tab', 'combobox', 'slider', 'row'];

internal.tapAt = async (x, y, hold = 50, { button = 'left', modifiers = [], clickCount = 1 } = {}) => {
  if (![x, y].every(Number.isFinite)) {
    throw new TypeError(`a click takes a point on the screen, not ${internal.formatJSON([x, y])}. An element is clicked with app.getByText("Save").click()`);
  }
  const keys = modifiers.map(name => internal.modifiers[name]);
  if (!['left', 'right'].includes(button) || !keys.every(Boolean) || !(Number.isInteger(clickCount) && clickCount > 0)) {
    throw new TypeError(`click: button is "left" or "right", clickCount a whole number, modifiers an array of ${Object.keys(internal.modifiers).join(', ')}`);
  }
  internal.stir();
  keys.forEach(key => native.ui.key(key, true));
  try {
    for (let click = 1; click <= clickCount; click++) {
      native.ui.press(x, y, button, click);
      await new Promise(resolve => native.ui.afterKeys(resolve));   // a menu closes again if the app is slow and learns of both at once
      await internal.sleep(hold);
      native.ui.release();
    }
  } finally {
    keys.forEach(key => native.ui.key(key, false));
  }
};

internal.swipe = () => {
  throw new Error("a macOS app takes no swipes or drags from a script so far. app.scrollTo(locator) and scrollToEnd() scroll");
};

internal.tap = async (e, opts) => {
  const { button, modifiers, clickCount } = opts;
  if (['window', 'menuitem', 'disclosure'].includes(e.role) && (button ?? modifiers ?? clickCount) !== undefined) {
    throw new Error(`tap: ${internal.describe(e)} takes no button, modifiers or clickCount`);
  }
  if (e.role === 'window') {   // it has come to the front by now
    if (!native.ax.isFront(e.ref)) {
      throw new Error(`tap: ${internal.describe(e)} stays behind an open menu or dialog`);
    }
    return;
  }
  if (e.role === 'menuitem') {
    internal.stir();
    native.ax.choose(e.ref);
    return;
  }
  if (e.role === 'disclosure') {   // SwiftUI says it is where it isn't, and its label does nothing
    internal.stir();
    native.ax.activate(e.ref);
    return;
  }
  if (e.role === 'spinbutton') {
    throw new Error(`tap: the halves of ${internal.describe(e)} count up and down: fill("3") sets it`);
  }
  await internal.tapAt(e.tapPoint.x, e.tapPoint.y, undefined, opts);
  await new Promise(resolve => native.ui.afterKeys(resolve));
  if (native.ui.missed()) {
    const why = `nothing in the app takes the click on ${internal.describe(e)}`;
    if (acting.includes(e.role) || button === 'right') {
      throw new Error(`tap: ${why}. Something without a name may be drawn over it`);
    }
    internal.run.warnings.push(why);
  }
};

const { adjust } = internal;
internal.adjust = async (locator, e, text, timeout) => {
  if (e.role !== 'textbox') {
    return adjust(locator, e, text, timeout);
  }
  const wrong = native.ax.pickDate(e.ref, text);
  if (wrong) {
    throw new Error(`fill: ${internal.describe(e)} can't be ${internal.formatJSON(text)}. It ${wrong}`);
  }
};

internal.ofWhat = ' of what scrolls in the key window';
// The parts of the key window that scroll, first down and then up: a list may stand anywhere.
internal.scrollable = () => {
  const areas = native.ui.scrollable();
  if (!areas.length) {
    throw new Error('nothing in the key window scrolls');
  }
  return areas.flatMap(([x, y]) => [[x, y, 'bottom'], [x, y, 'top']]);
};

const windowOf = async (action, locator, opts) => {
  const e = await locator._one(action, opts);
  if (e.role !== 'window') {
    throw new Error(`${action}: ${internal.describe(e)} is no window. app.getByRole("window", { name: "…" }) finds one`);
  }
  internal.stir();
  return e;
};
const again = async ({ ref }) => (await internal.collect({ windows: true })).find(e => e.ref === ref);
const { activate, scrollToEnd } = Locator.prototype;
const methods = {
  async scrollToEnd(opts) {   // of its own window
    return scrollToEnd.call(this, { ...opts, reach: true });
  },
  async activate(opts) {
    await activate.call(this, opts);
    await internal.waitForInput();
  },
  async dblclick(opts) {
    return this.tap({ ...opts, clickCount: 2 });
  },
  // close(): what the window's close button does
  async close(opts) {
    const e = await windowOf('close', this, opts);
    if (!native.ax.close(e.ref)) {
      throw new Error(`close: ${internal.describe(e)} has no close button`);
    }
    await internal.waitForInput();
    if (await again(e)) {
      throw new Error(`close: the app keeps ${internal.describe(e)} open. app.snapshot() shows whether it asks something`);
    }
  },
  // resize({ width, height }): the whole window, in points; its upper left corner stays if it then fits on the display
  async resize({ width, height, ...opts } = {}) {
    if (![width, height].every(n => Number.isFinite(n) && n > 0)) {
      throw new TypeError('resize takes { width, height } in points');
    }
    const e = await windowOf('resize', this, opts);
    if (!native.ax.resize(e.ref, width, height)) {
      throw new Error(`resize: ${internal.describe(e)} has a fixed size`);
    }
    await internal.waitForIdle();
    const { frame } = await again(e);
    if (Math.abs(frame.width - width) > 1 || Math.abs(frame.height - height) > 1) {
      throw new Error(`resize: the app has ${internal.describe(e)} be ${frame.width}x${frame.height}, not ${width}x${height}`);
    }
  },
};
for (const [name, value] of Object.entries(methods)) {
  Object.defineProperty(Locator.prototype, name, { value, writable: true });
}

let told = 0;   // of the opened URLs
const waitForInput = internal.waitForInput;
internal.waitForInput = async () => {
  await waitForInput();
  const why = native.ui.nothing(), opened = native.openedURLs().map(({ url }) => url);
  if (opened.length > told) {
    internal.run.warnings.push(`the app opened ${opened.slice(told).join(', ')}, which stays in app.openedURLs(): SkyRoom gives it to no other app`);
    told = opened.length;
  }
  if (native.ui.missed()) {
    internal.run.warnings.push('nothing in the app takes the click');
  }
  if (/ takes Escape$/.test(why)) {   // pressed to be sure
    internal.run.warnings.push(why);
  } else if (why) {
    throw new Error(`nothing came of it: ${why}`);
  }
};
