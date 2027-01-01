// desktop.js — what a mouse, windows and menus add to the API, and what of a finger there isn't. Only where there is a mouse.

if (!native.ui.press) {
  return;
}
const { Locator } = internal;
const acting = ['button', 'link', 'textbox', 'searchbox', 'checkbox', 'switch', 'radio', 'tab', 'combobox', 'slider', 'row'];

internal.tapAt = async (x, y, hold = 50, { button = 'left', modifiers = [], clickCount = 1, what } = {}) => {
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
      internal.sent(click === 1 && what);
      await internal.keysHandled();   // a menu closes again if the app is slow and learns of both at once
      await internal.sleep(hold);
      native.ui.release();
    }
  } finally {
    keys.forEach(key => native.ui.key(key, false));
  }
};

const taken = async what => {
  await internal.keysHandled();
  const why = native.ui.nothing();
  if (why) {
    throw new Error(`${what}: ${why}`);
  }
};

const begin = what => {
  if (native.ui.inMenu()) {
    throw new Error(`${what}: a menu is open. app.press("Escape") closes it`);
  }
  internal.stir();
};

internal.swipe = async (x0, y0, x1, y1, duration = 300, hold = 50, what) => {
  if (![x0, y0, x1, y1].every(Number.isFinite)) {
    throw new TypeError(`a drag takes points on the screen, not ${internal.formatJSON([x0, y0, x1, y1])}`);
  }
  begin('drag');
  native.ui.press(x0, y0, 'left', 1);
  internal.sent(what);
  try {
    await internal.keysHandled();
    await internal.sleep(hold);
    const steps = Math.max(2, Math.round(duration / 16));
    for (let i = 1; i <= steps; i++) {
      native.ui.drag((x1 - x0) * i / steps, (y1 - y0) * i / steps);
      await internal.sleep(duration / steps);
    }
    await internal.keysHandled();
  } finally {
    native.ui.release();
  }
  await taken('drag');
  if (native.ui.missed()) {
    throw new Error('drag: nothing in the app takes it');
  }
  if (native.ui.undragged()) {
    internal.run.warnings.push('the app takes the press of the drag, but not the moves after it');
  }
};

const mouse = {
  // move(x, y): without a button down, for what hover() doesn't name
  move: async (x, y) => {
    if (![x, y].every(Number.isFinite)) {
      throw new TypeError(`mouse.move takes a point on the screen, not ${internal.formatJSON([x, y])}. app.getByText("Save").hover() moves over an element`);
    }
    begin('mouse.move');
    native.ui.move(x, y);
    await taken('mouse.move');
    await internal.waitForIdle();
  },
  // wheel(dx, dy): what is under the pointer goes on by so many points, to the right and down
  wheel: async (dx, dy) => {
    if (![dx, dy].every(Number.isFinite)) {
      throw new TypeError(`mouse.wheel takes how far to scroll to the right and down, not ${internal.formatJSON([dx, dy])}`);
    }
    begin('mouse.wheel');
    if (!native.ui.wheel(dx, dy)) {
      throw new Error('mouse.wheel: the pointer is over no window. hover() or app.mouse.move(x, y) first');
    }
    await taken('mouse.wheel');
    await internal.waitForIdle();
  },
};
internal.mouse = mouse;

internal.pressPoint = async (action, e, at) => {
  if (['window', 'menuitem', 'disclosure'].includes(e.role) || e.groups[0]?.kind === 'menubar') {
    throw new Error(`${action}: ${internal.describe(e)} has no place for the pointer`);
  }
  const x = e.frame.x + at?.x, y = e.frame.y + at?.y, f = e.visibleFrame;
  if (at && !(x >= f.x && x < f.x + f.width && y >= f.y && y < f.y + f.height)) {
    throw new Error(`${action}: ${internal.formatJSON(at)} is outside of what is seen of ${internal.describe(e)}`);
  }
  const p = at ? await internal.tapPoint(e, { x, y }) : e.tapPoint;
  if (p.covered) {
    throw new Error(`${action}: ${internal.describe(e)} is covered by ${p.covered} at ${internal.formatJSON(at)}`);
  }
  return [p.x, p.y];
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
    internal.sent(opts.what);
    native.ax.choose(e.ref);
    return;
  }
  if (e.role === 'disclosure') {   // SwiftUI says it is where it isn't, and its label does nothing
    internal.stir();
    internal.sent(opts.what);
    native.ax.activate(e.ref);
    return;
  }
  if (e.role === 'spinbutton') {
    throw new Error(`tap: the halves of ${internal.describe(e)} count up and down: fill("3") sets it`);
  }
  await internal.tapAt(e.tapPoint.x, e.tapPoint.y, undefined, opts);
  await internal.keysHandled();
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
  if (e.role !== 'textbox' || internal.isOnPage(e)) {
    return adjust(locator, e, text, timeout);
  }
  let wrong;
  if (!internal.sending(`${locator}.fill(…)`, () => !(wrong = native.ax.pickDate(e.ref, text)))) {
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
  return areas.flatMap(([x, y, spot]) => [[x, y, 'bottom', spot], [x, y, 'top', spot]]);
};

const windowOf = async (action, locator, opts) => {
  const e = await locator._one(action, opts);
  if (e.role !== 'window') {
    throw new Error(`${action}: ${internal.describe(e)} is no window. app.getByRole("window", { name: "…" }) finds one`);
  }
  internal.stir();
  return e;
};
const again = ({ ref }) => internal.nodes(native.ax.collect(true)).find(e => e.ref === ref);
const { activate, scrollToEnd, dragTo, tap } = Locator.prototype;
const methods = {
  async hover({ position, timeout, ...rest } = {}) {
    if (Object.keys(rest).length) {
      throw new TypeError(`hover takes { position: { x, y }, timeout }, not ${internal.formatJSON(rest)}`);
    }
    const e = await this._one('hover', { timeout, enabled: false, reach: true });
    await mouse.move(...await internal.pressPoint('hover', e, position));
  },
  async dragTo(target, opts) {
    return dragTo.call(this, target, { hold: 50, ...opts });
  },
  async swipe() {
    throw new Error('swipe: a mouse has none. app.scrollTo(locator) and app.mouse.wheel(dx, dy) scroll, dragTo(locator) and app.swipe(x0, y0, x1, y1) drag');
  },
  async scrollToEnd(opts) {   // of its own window
    return scrollToEnd.call(this, { ...opts, reach: true });
  },
  async activate(opts) {
    await activate.call(this, opts);
    await internal.waitForInput(opts);
  },
  async tap(opts) {
    if (opts?.clickCount > 1) {   // before the element is looked for: it can move meanwhile
      await internal.sleep(native.ui.clickCounts() * 1000);
    }
    await tap.call(this, opts);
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
    internal.sent(`${this}.close()`);
    await internal.waitForInput(opts);
    if (again(e)) {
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
    const { frame } = again(e);
    if (Math.abs(frame.width - width) > 1 || Math.abs(frame.height - height) > 1) {
      throw new Error(`resize: the app has ${internal.describe(e)} be ${frame.width}x${frame.height}, not ${width}x${height}`);
    }
  },
};
methods.click = methods.tap;
for (const [name, value] of Object.entries(methods)) {
  Object.defineProperty(Locator.prototype, name, { value, writable: true });
}

let told = 0;   // of the opened URLs
const waitForInput = internal.waitForInput;
internal.waitForInput = async opts => {
  await waitForInput(opts);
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
