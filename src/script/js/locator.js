// locator.js — Playwright-style locators over the accessibility elements: app.getByRole("button", { name: "Save" }).
//
// A locator is a query, run again each time it is used, so it keeps working while the UI re-renders. Actions wait for
// their element: it must exist, be the only match (strict), be on screen (scrolled into view if it isn't), be
// enabled, and have stopped moving; then they act through real touches and keys, and wait for the UI to settle.

const { poll, waitForIdle, defaults } = internal;

const normalize = s => String(s).replace(/\s+/g, ' ').trim();
// Names match case-insensitively by substring, exactly with { exact: true }, or by a RegExp.
const matches = (actual, expected, exact) => {
  actual = normalize(actual);
  if (expected instanceof RegExp) {
    return expected.test(actual);
  }
  return exact ? actual === normalize(expected) : actual.toLowerCase().includes(normalize(expected).toLowerCase());
};
const show = v => v instanceof RegExp ? String(v) : typeof v === 'string' ? `'${JSON.stringify(v).slice(1, -1).replace(/\\"/g, '"').replace(/'/g, "\\'")}'` : String(v);
const showOptions = o => {
  const parts = Object.entries(o).filter(([, v]) => v !== undefined).map(([k, v]) => `${k}: ${show(v)}`);
  return parts.length ? `, { ${parts.join(', ')} }` : '';
};
const tapPoint = e => [e.tapPoint.x, e.tapPoint.y];
const isTextbox = e => e.role === 'textbox' || e.role === 'searchbox' || e.traits.includes('AXComboBox');   // one of AppKit's to type into

const levenshtein = (a, b) => {
  let prev = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    const cur = [i];
    for (let j = 1; j <= b.length; j++) {
      cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    }
    prev = cur;
  }
  return prev[b.length];
};

class Locator {
  // select(elements) -> the matching elements, in reading order. query: what was asked for ({ role, text, id }), to
  // suggest near matches when nothing matches.
  constructor(description, select, query = {}) {
    this._description = description;
    this._select = select;
    this._query = query;
  }
  toString() {
    return this._description;
  }
  async _find() {
    await internal.ready();
    let elements = await internal.collect();
    if (this._query.role === 'window') {
      elements = await internal.collect({ windows: true });
    }
    if (this._query.role === 'menuitem' && !elements.some(e => e.role === 'menuitem')) {   // no menu is open
      elements = await internal.collect({ menuBar: true });
    }
    return { elements, found: this._select(elements) };
  }
  _narrow(suffix, f) {
    const select = this._select;
    return new Locator(this._description + suffix, els => f(select(els)), this._query);
  }

  first() {
    return this._narrow('.first()', m => m.slice(0, 1));
  }
  last() {
    return this._narrow('.last()', m => m.slice(-1));
  }
  nth(i) {
    return this._narrow(`.nth(${i})`, m => (i < 0 ? m.slice(m.length + i) : m.slice(i)).slice(0, 1));
  }
  // filter({ hasText, hasNotText, visible }): hasText matches the name or the value
  filter({ hasText, hasNotText, visible } = {}) {
    const has = (e, t) => matches(e.name, t) || matches(e.value, t);
    return this._narrow(`.filter(${showOptions({ hasText, hasNotText, visible }).slice(2)})`, m => m.filter(e =>
      (hasText === undefined || has(e, hasText)) && (hasNotText === undefined || !has(e, hasNotText)) &&
      (visible === undefined || e.visible === visible)));
  }

  // ---- reading (no waiting, except info/text/value, which wait for the element to exist)
  async count() {
    return (await this._find()).found.length;
  }
  async all() {
    return Array.from({ length: await this.count() }, (_, i) => this.nth(i));
  }
  async isVisible() {
    const { found } = await this._find();
    return found.length > 0 && found[0].visible;
  }
  async isEnabled() {
    const { found } = await this._find();
    return found.length > 0 && !found[0].disabled;
  }
  // info(): the element's record: { ref, role, name, value, id, traits, selected, disabled, focused, frame, visible, … }
  async info(opts = {}) {
    return this._one('info', { ...opts, visible: false, enabled: false, stable: false });
  }
  async text(opts) {
    return (await this.info(opts)).name;
  }
  async value(opts) {
    return (await this.info(opts)).value;
  }

  // waitFor({ state: "visible" | "hidden" | "attached" | "detached", timeout })
  async waitFor({ state = 'visible', timeout = defaults.timeout } = {}) {
    const reached = { visible: f => f.length === 1 && f[0].visible, hidden: f => !f.some(e => e.visible),
                      attached: f => f.length > 0, detached: f => f.length === 0 }[state];
    if (!reached) {
      throw new Error(`waitFor: state is "visible", "hidden", "attached" or "detached", not ${show(state)}`);
    }
    const r = await poll(async () => {
      const { found } = await this._find();
      if (state === 'visible' && found.length > 1) {
        return { done: true, error: this._strictError('waitFor', found) };
      }
      return { done: reached(found) };
    }, timeout);
    if (r.error) {
      throw r.error;
    }
    if (!r.done) {
      throw new Error(`waitFor: timed out after ${timeout} ms waiting for ${this} to be ${state}`);
    }
  }

  // ---- acting
  async tap(opts = {}) {
    const e = await this._one('tap', { ...opts, reach: true });
    await internal.tap(e, opts);
    await internal.waitForInput();
  }
  async longPress({ duration = 800, ...opts } = {}) {
    const e = await this._one('longPress', { ...opts, reach: true });
    await internal.tapAt(...tapPoint(e), duration);
    await waitForIdle();
  }
  // dragTo(target): press until iOS lifts what is there (under 450 ms, a LongPressGesture 500) but opens no context menu
  // yet (700 ms), then move it to the target
  async dragTo(target, { hold = 550, duration = 500, sourcePosition, targetPosition, timeout } = {}) {
    if (!(target instanceof Locator)) {
      throw new TypeError('dragTo takes a locator; app.swipe goes from point to point');
    }
    const point = ({ frame, visibleFrame: f }, at) => at ? [frame.x + at.x, frame.y + at.y] : [f.x + f.width / 2, f.y + f.height / 2];
    await target._one('dragTo', { timeout, enabled: false });
    const from = await this._one('dragTo', { timeout, reach: true });
    const [to] = (await target._find()).found;   // before the press: an open context menu hides it
    if (!to?.visible) {
      throw new Error(`dragTo: ${this} and ${target} don't fit on the screen at the same time`);
    }
    await internal.swipe(...point(from, sourcePosition), ...point(to, targetPosition), duration, hold);
    await waitForIdle();
  }
  // swipe("left"): a finger over the middle half of the element
  async swipe(direction, { duration, timeout } = {}) {
    const way = { up: [0, -1], down: [0, 1], left: [-1, 0], right: [1, 0] }[direction];
    if (!way) {
      throw new TypeError(`swipe: the direction is "up", "down", "left" or "right", not ${show(direction)}`);
    }
    const { visibleFrame: f } = await this._one('swipe', { timeout, enabled: false, reach: true });
    const x = f.x + f.width / 2, y = f.y + f.height / 2, dx = way[0] * f.width / 4, dy = way[1] * f.height / 4;
    await internal.swipe(x - dx, y - dy, x + dx, y + dy, duration);
    await waitForIdle();
  }
  // fill(text): focus the text field, replace what is in it with text; a slider is set to it (slider.js)
  async fill(text, opts = {}) {
    const e = await this._one('fill', { ...opts, reach: true });
    if (e.role === 'slider' || e.role === 'spinbutton' || e.traits.includes('AXDateTimeArea')) {
      await internal.adjust(this, e, String(text), opts.timeout ?? defaults.timeout);
    } else {
      await this._focus('fill', opts, e);
      await internal.fill('fill', text);
    }
    await internal.waitForInput();
  }
  // type(text): focus the text field, type text where the cursor is
  async type(text, opts = {}) {
    await this._focus('type', opts);
    await internal.type('type', text);
    await internal.waitForInput();
  }
  // press(key): a key (Playwright's names: "Enter", "Meta+A"…), into the element if it is a text field
  async press(key, opts = {}) {
    const e = await this._one('press', opts);
    if (isTextbox(e) && !e.focused) {
      await this._focus('press', opts);
    }
    internal.press(key);
    await internal.waitForInput();
  }
  async scrollIntoView(opts = {}) {
    await this._one('scrollIntoView', { ...opts, enabled: false, stable: false });
  }
  // scrollToEnd({ edge }): what the element is in, a carousel for one, to its end
  async scrollToEnd({ edge, ...opts } = {}) {
    const { visibleFrame: f, tapPoint } = await this._one('scrollToEnd', { ...opts, enabled: false }), p = opts.reach && tapPoint;
    return internal.scrollToEnd(p?.x ?? f.x + f.width / 2, p?.y ?? f.y + f.height / 2, { edge, timeout: opts.timeout });
  }
  // activate(): the element's accessibility action (what a VoiceOver double tap does), for when a tap can't reach it
  async activate(opts = {}) {
    const e = await this._one('activate', { ...opts, visible: false });
    if (!native.ax.activate(e.ref)) {
      throw new Error(`activate: ${internal.describe(e)} has no accessibility action, so VoiceOver taps it: use tap()`);
    }
    await waitForIdle();
  }

  // ---- waiting for the one element this locator names, until it is ready for `action`; with reach, its tapPoint is then
  // where a touch gets to it (axtap.m)
  async _one(action, { timeout: given, visible = true, enabled = true, stable = true, reach = false } = {}) {
    const timeout = given ?? defaults.timeout;
    let scrolls = 0, lastFrame, coveredSince, raised;
    const scroll = async e => {
      if (scrolls < 3 && native.ax.scrollIntoView(e.ref, scrolls > 0)) {
        scrolls++;
        await waitForIdle({ timeout: 1000 });
      }
      return scrolls ? ' (scrolling didn\'t help)' : '';
    };
    const r = await poll(async () => {
      let { elements, found } = await this._find();
      if (raised) {   // now in another place among the others: .nth() would give another one
        found = elements.filter(e => e.ref === raised);
      }
      const { over, error } = !found.length && this._behind(action, elements) || {};
      if (error) {   // a popover the app may close itself, a menu only while it is just closing: for less than a second
        coveredSince ??= native.clock.uptime();
        return { done: over === 'menu' && given === undefined && native.clock.uptime() - coveredSince > 1000, error };
      }
      coveredSince = undefined;
      if (!found.length) {
        return { done: false, why: 'no element matches', elements };
      }
      if (found.length > 1) {
        return { done: true, error: this._strictError(action, found) };
      }
      const e = found[0];
      if (visible && !e.visible) {
        return { done: false, why: `${internal.describe(e)} is off screen` + await scroll(e) };
      }
      if (enabled && e.disabled) {
        return { done: false, why: `${internal.describe(e)} is disabled` };
      }
      if (stable) {   // the same frame twice in a row
        const f = JSON.stringify(e.visibleFrame);
        if (f !== lastFrame) {
          lastFrame = f;
          return { done: false, why: `${internal.describe(e)} keeps moving` };
        }
        if (native.ui.transitioning() || native.ui.handlingInput()) {
          return { done: false, why: 'the screen is in the middle of a transition' };
        }
      }
      if (reach && native.ax.raise?.(e.ref)) {
        raised = e.ref;
        return { done: false, why: 'its window is coming to the front' };
      }
      if (reach) {
        const p = native.ax.tapPoint(e.ref, e.visibleFrame);
        if (p?.animated) {
          return { done: false, why: `${internal.describe(e)} is in an animation without .allowUserInteraction, in which UIKit drops touches` };
        }
        if (!p || p.covered) {
          return { done: false, why: `${internal.describe(e)} is covered by ${p?.covered}${await scroll(e)}; activate() does its action all the same` };
        }
        e.tapPoint = p;
      }
      return { done: true, element: e };
    }, timeout);
    if (r.error) {
      throw r.error;
    }
    if (r.done) {
      return r.element;
    }
    throw new Error(`${action}: timed out after ${timeout} ms waiting for ${this}: ${r.why}` + (r.elements ? this._suggestions(r.elements) : ''));
  }

  async _focus(action, opts, e) {
    e ??= await this._one(action, { ...opts, reach: true });
    if (!isTextbox(e)) {
      throw new Error(`${action}: ${this} is ${internal.describe(e)}, not a text field` + (e.role === 'combobox' ? '. Tap it, then its menuitem' : ''));
    }
    if (e.focused) {
      return;
    }
    await internal.tapAt(...tapPoint(e));
    // the first text focus in an app can block its main thread for seconds (hid.md): wait for the focus to land
    const timeout = opts.timeout ?? defaults.timeout;
    let looks = 0;
    const r = await poll(async () => {
      const { elements, found: now } = await this._find(), same = elements.filter(({ ref }) => ref === e.ref);
      const found = same.length ? same : now;   // its window may have moved it among the others
      const done = found.length === 1 && found[0].focused;
      if (!done && ++looks === 10 && found.length === 1) {   // a page may drop a tap that comes right after another
        const p = native.ax.tapPoint(found[0].ref);
        if (p?.page) {
          await internal.tapAt(p.x, p.y);
        }
      }
      return { done };
    }, timeout);
    if (!r.done) {
      throw new Error(`${action}: tapped ${this}, but it didn't get keyboard focus within ${timeout} ms`);
    }
  }

  // Why nothing matches, if the element is behind an open menu or popover: { over, error }.
  _behind(action, elements) {
    const over = elements.flatMap(e => e.groups).find(g => ['menu', 'popover', 'sheet', 'dialog'].includes(g.kind))?.kind;
    const [e] = over ? this._select(native.ax.collect(true)) : [];
    return e && { over, error: new Error(`${action}: ${this} is ${internal.describe(e)}, behind an open ${over}` +
      (over === 'menu' || over === 'popover' ? `. app.press("Escape") closes the ${over}` : '')) };
  }

  _strictError(action, found) {
    const list = found.slice(0, 8).map(e => `  - ${internal.describe(e)}`);
    if (found.length > 8) {
      list.push(`  … and ${found.length - 8} more`);
    }
    return new Error(`${action}: ${this} matches ${found.length} elements; narrow it down (exact: true, .filter(), .first(), .nth(i)) ` +
                     `or use app.ref():\n${list.join('\n')}`);
  }

  // ". Similar: …" — elements whose name or identifier is close to what was asked for (any role), closest first.
  _suggestions(elements) {
    const { role, id } = this._query, text = id ?? this._query.text;
    const look = role === 'menuitem' ? 'app.snapshot({ menuBar: true })' : 'app.snapshot()';
    if (typeof text !== 'string' || !text) {
      return `. ${look} shows what is on screen`;
    }
    const q = normalize(text).toLowerCase();
    const near = elements.map(e => {
      const name = normalize(id ? e.id : e.name).toLowerCase();
      const d = name.includes(q) || e.id.toLowerCase().includes(q) ? 0 : name ? Math.min(levenshtein(q, name), levenshtein(q, name.slice(0, q.length + 2))) : Infinity;
      return { e, d: d + (role && e.role !== role ? 0.5 : 0) };
    }).filter(c => c.d <= Math.max(2, q.length * 0.4)).sort((a, b) => a.d - b.d);
    const more = elements.some(e => e.groups.some(g => / of \d+ rows$/.test(g.note))) ? '. app.scrollTo(locator) finds a row further down in a list' : '';
    if (!near.length) {
      return `. Nothing on screen has a similar ${id ? 'identifier' : 'name'}; ${look} shows what is there${more}`;
    }
    return `. Similar: ${near.slice(0, 5).map(c => internal.describe(c.e)).join(', ')}${more}`;
  }
}
internal.Locator = Locator;
internal.tap = e => internal.tapAt(...tapPoint(e));

// The ways to make a locator (app.getByRole and so on).
internal.locators = {
  // getByRole(role, { name, exact, selected, disabled }): roles as app.snapshot() shows them
  getByRole(role, { name, exact, selected, disabled } = {}) {
    role = role === 'searchfield' ? 'searchbox' : role;
    if (!native.ax.roles.includes(role)) {
      throw new Error(`getByRole: there is no role ${show(role)}; the roles are ${native.ax.roles.join(', ')}`);
    }
    return new Locator(`getByRole(${show(role)}${showOptions({ name, exact, selected, disabled })})`,
      els => els.filter(e => e.role === role && (name === undefined || matches(e.name, name, exact)) &&
                             (selected === undefined || e.selected === selected) && (disabled === undefined || e.disabled === disabled)),
      { role, text: name });
  },
  // getByText(text, { exact }): elements whose name (accessibility label) matches
  getByText(text, { exact } = {}) {
    return new Locator(`getByText(${show(text)}${showOptions({ exact })})`, els => els.filter(e => matches(e.name, text, exact)), { text });
  },
  // getByLabel(text, { exact }): controls (anything but text and headings) whose name matches
  getByLabel(text, { exact } = {}) {
    return new Locator(`getByLabel(${show(text)}${showOptions({ exact })})`,
      els => els.filter(e => e.role !== 'text' && e.role !== 'heading' && matches(e.name, text, exact)), { text });
  },
  // getByPlaceholder(text, { exact }): empty text fields, whose value is their placeholder
  getByPlaceholder(text, { exact } = {}) {
    return new Locator(`getByPlaceholder(${show(text)}${showOptions({ exact })})`,
      els => els.filter(e => isTextbox(e) && (matches(e.value, text, exact) || matches(e.name, text, exact))), { text });
  },
  // getByTestId(id): the element with this accessibility identifier (a string, exactly, or a RegExp)
  getByTestId(id) {
    return new Locator(`getByTestId(${show(id)})`, els => els.filter(e => id instanceof RegExp ? id.test(e.id) : e.id === id), { id });
  },
  // ref("e4"): the element a snapshot showed with that ref; if it has been replaced, the one that looks the same
  ref(ref) {
    if (!internal.signatureOf(ref)) {
      throw new Error(`ref: no element has had ref ${show(ref)}; refs come from app.snapshot()`);
    }
    return new Locator(`ref(${show(ref)})`, elements => {
      const els = internal.withParts(elements);
      const same = els.filter(e => e.ref === ref);
      if (same.length) {
        return same;
      }
      const sig = internal.signatureOf(ref);
      return els.filter(e => internal.signature(e) === sig);
    }, { role: internal.roleOf(ref) });
  },
};

// The shortest locator that finds `e` and nothing else among `elements`; a part of one has only its ref.
internal.locatorOf = (e, elements) => {
  const { getByTestId, getByRole, ref } = internal.locators, { role, name, id } = e;
  const tries = [id && getByTestId(id), name && getByRole(role, { name }), name && getByRole(role, { name, exact: true })].filter(Boolean);
  const finds = locator => {
    const found = locator._select(elements);
    return found.length === 1 && found[0] === e;
  };
  const same = getByRole(role, name ? { name, exact: true } : {}), i = same._select(elements).indexOf(e);
  return tries.find(finds) ?? (i < 0 ? ref(e.ref) : same.nth(i));
};
