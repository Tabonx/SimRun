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
    return new RegExp(expected).test(actual);   // a copy, as one with /g or /y goes on where it last matched
  }
  return exact ? actual === normalize(expected) : actual.toLowerCase().includes(normalize(expected).toLowerCase());
};
const show = v => v instanceof RegExp ? String(v) : typeof v === 'string' ? `'${JSON.stringify(v).slice(1, -1).replace(/\\"/g, '"').replace(/'/g, "\\'")}'` : String(v);
const showAll = v => Array.isArray(v) ? `[${v.map(show).join(', ')}]` : show(v);
const showOptions = o => {
  const parts = Object.entries(o).filter(([, v]) => v !== undefined).map(([k, v]) => `${k}: ${showAll(v)}`);
  return parts.length ? `, { ${parts.join(', ')} }` : '';
};
const tapPoint = e => [e.tapPoint.x, e.tapPoint.y];
const pointIn = ({ frame, visibleFrame: f }, at) => at ? [frame.x + at.x, frame.y + at.y] : [f.x + f.width / 2, f.y + f.height / 2];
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

const lines = (found, most = 8) => found.slice(0, most).map(e => `\n  - ${internal.describe(e)}`).join('') +
  (found.length > most ? `\n  … and ${found.length - most} more` : '');

let wantsViews = false;   // a locator may find a view that is around elements: getByTestId() without an element, ref() of a view

class Locator {
  // select(elements) -> the matching elements, in reading order. query: what was asked for ({ role, text, id, ref }), to
  // suggest near matches when nothing matches, and the locator it looks inside, if any: { outer }, or those that or() joined:
  // { either }. own(elements): what it selects among these themselves, without looking inside that one.
  constructor(description, select, query = {}, own = select) {
    this._description = description;
    this._select = select;
    this._query = query;
    this._own = own;
  }
  toString() {
    return this._description;
  }
  async _find() {
    await internal.ready();
    const place = this._place(), behind = place === 'every window';
    let elements = await internal.collect({ behind });   // each window counts, whatever is in front of it
    if (place === 'the menus' && !elements.some(e => e.role === 'menuitem')) {   // no menu is open
      elements = await internal.collect({ menuBar: true });
    }
    elements = internal.nodes(elements);
    wantsViews = false;
    const found = this._select(elements);
    if (!wantsViews || native.ax.menuBar) {
      return { elements, found };
    }
    elements = internal.nodes(internal.noted(native.ax.collect(behind, true)));
    return { elements, found: this._select(elements) };
  }
  _inside(inner) {
    const select = els => inner._select([...new Set(this._select(els).flatMap(internal.inside))]);
    return new Locator(`${this}.${inner}`, select, { ...inner._query, outer: this }, inner._own);
  }
  _narrow(suffix, f) {
    const { _select: select, _own: own } = this;
    return new Locator(this._description + suffix, els => f(select(els)), this._query, els => f(own(els)));
  }
  // where it looks: of an iOS app always at what is in front
  _place() {
    const { either, role, outer } = this._query, ofMenu = role === 'menuitem' || role === 'menu' || outer?._place() === 'the menus';
    return either ? either[0]._place() : role === 'window' ? 'every window' : native.ax.menuBar && ofMenu ? 'the menus' : 'what is in front';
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
  // or(locator): what this one or the other matches
  or(other) {
    if (!(other instanceof Locator)) {
      throw new TypeError(`or takes a locator, not ${show(other)}`);
    }
    if (this._place() !== other._place()) {
      throw new TypeError(`or takes a locator that looks in the same place: ${this} looks in ${this._place()}, ${other} in ${other._place()}. ` +
        'Ask each with isVisible()');
    }
    return new Locator(`${this}.or(${other})`, els => {
      const found = new Set([...this._select(els), ...other._select(els)]);
      return internal.withParts(els).filter(e => found.has(e));
    }, { either: [this, other] });
  }
  // filter({ hasText, hasNotText, has, visible }): hasText matches the name or the value, or a text in a container
  filter({ hasText, hasNotText, has, visible, ...rest } = {}) {
    if (Object.keys(rest).length || (has !== undefined && !(has instanceof Locator))) {
      throw new TypeError('filter takes hasText, hasNotText, has: a locator, and visible');
    }
    const says = (e, t) => matches(e.name, t) || matches(e.value, t) || (e.container && matches(internal.textOf(e), t));
    return this._narrow(`.filter(${showOptions({ hasText, hasNotText, has, visible }).slice(2)})`, m => m.filter(e =>
      (hasText === undefined || says(e, hasText)) && (hasNotText === undefined || !says(e, hasNotText)) &&
      (!has || has._select(internal.inside(e)).length > 0) && (visible === undefined || e.visible === visible)));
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
    return internal.withActions(await this._one('info', { ...opts, visible: false, enabled: false, stable: false }));
  }
  async text(opts) {
    return internal.textOf(await this.info(opts));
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
    let elements, found;
    const r = await poll(async () => {
      ({ elements, found } = await this._find());
      if (state === 'visible' && found.length > 1) {
        return { done: true, error: this._strictError('waitFor', found) };
      }
      return { done: reached(found) };
    }, timeout);
    if (r.error) {
      throw r.error;
    }
    if (!r.done) {
      const why = found.length ? `${internal.describe(found.find(e => e.visible) ?? found[0])} is there` : this._absent(elements);
      throw new Error(`waitFor: timed out after ${timeout} ms waiting for ${this} to be ${state}: ${why}`);
    }
  }

  // ---- acting
  async tap(opts = {}) {
    const { button, clickCount, modifiers } = opts;
    const e = await this._one('tap', { ...opts, reach: true });
    await internal.tap(e, { ...opts, what: `${this}.tap(${showOptions({ button, clickCount, modifiers }).slice(2)})` });
    await internal.waitForInput(opts);
  }
  async longPress({ duration = 800, ...opts } = {}) {
    const e = await this._one('longPress', { ...opts, reach: true });
    await internal.tapAt(...tapPoint(e), duration, { what: `${this}.longPress()` });
    await waitForIdle();
  }
  // dragTo(target): press until iOS lifts what is there (under 450 ms, a LongPressGesture 500) but opens no context menu
  // yet (700 ms), then move it to the target
  async dragTo(target, { hold = 550, duration = 500, sourcePosition, targetPosition, timeout } = {}) {
    if (!(target instanceof Locator)) {
      throw new TypeError('dragTo takes a locator; app.swipe goes from point to point');
    }
    const over = await target._one('dragTo', { timeout, enabled: false });
    if (!over.visibleFrame.width) {
      throw new Error(`dragTo: ${internal.describe(over)} has no place on the screen`);
    }
    const from = await this._one('dragTo', { timeout, reach: true });
    const [to] = (await target._find()).found;   // before the press: an open context menu hides it
    if (!to?.visible) {
      throw new Error(`dragTo: ${this} and ${target} don't fit on the screen at the same time`);
    }
    await internal.swipe([...await internal.pressPoint('dragTo', from, sourcePosition), ...pointIn(to, targetPosition)], duration, hold, `${this}.dragTo(${target})`);
    await waitForIdle();
  }
  // swipe("left"): a finger over the middle half of the element
  async swipe(direction, { duration, timeout } = {}) {
    const way = { up: [0, -1], down: [0, 1], left: [-1, 0], right: [1, 0] }[direction];
    if (!way) {
      throw new TypeError(`swipe: the direction is "up", "down", "left" or "right", not ${show(direction)}`);
    }
    const e = await this._one('swipe', { timeout, enabled: false, reach: true });
    const [x, y] = pointIn(e), dx = way[0] * e.visibleFrame.width / 4, dy = way[1] * e.visibleFrame.height / 4;
    await internal.swipe([x - dx, y - dy, x + dx, y + dy], duration, undefined, `${this}.swipe(${show(direction)})`);
    await waitForIdle();
  }
  // fill(text): focus the text field, replace what is in it with text; a slider is set to it (slider.js)
  async fill(text, opts = {}) {
    const e = await this._one('fill', { ...opts, reach: true });
    if (e.role === 'slider' || e.role === 'spinbutton' || e.traits.includes('AXDateTimeArea')) {
      await internal.adjust(this, e, String(text), opts.timeout ?? defaults.timeout);
    } else if (!await internal.setDate(e, String(text), `${this}.fill(…)`)) {
      await this._edit('fill', opts, e);
      await internal.fill('fill', text, `${this}.fill(…)`);
    }
    await internal.waitForInput(opts);
  }
  // type(text): focus the text field, type text where the cursor is
  async type(text, opts = {}) {
    await this._edit('type', opts);
    await internal.type('type', text, `${this}.type(…)`);
    await internal.waitForInput(opts);
  }
  // press(key): a key (Playwright's names: "Enter", "Meta+A"…), into the element if it is a text field
  async press(key, opts = {}) {
    const e = await this._one('press', opts);
    if (isTextbox(e) && !e.focused) {
      await this._focus('press', opts);
    }
    internal.press(key, this);
    await internal.waitForInput(opts);
  }
  async scrollIntoView(opts = {}) {
    await this._one('scrollIntoView', { ...opts, enabled: false, stable: false });
  }
  // scrollToEnd({ edge }): what the element is in, a carousel for one, to its end
  async scrollToEnd({ edge, ...opts } = {}) {
    const e = await this._one('scrollToEnd', { ...opts, enabled: false });
    return internal.scrollToEnd(...opts.reach && e.tapPoint ? tapPoint(e) : pointIn(e), { edge, timeout: opts.timeout });
  }
  // screenshot({ path, scale }): the part of it that is in sight, which is all of it if it fits
  async screenshot({ path, scale, timeout, ...rest } = {}) {
    if (typeof path !== 'string' || Object.keys(rest).length) {
      throw new TypeError('screenshot of a locator takes { path: "row.png" }, scale: 1 for one pixel per point, and timeout');
    }
    const look = ref => this._one('screenshot', { timeout, enabled: false, front: true, ref });
    const { ref, frame: f, visibleFrame: seen } = await look();
    if ((seen.width < f.width - 1 || seen.height < f.height - 1) && native.ax.scrollIntoView(ref, true)) {
      await waitForIdle();
    }
    return internal.screenshot({ path, scale, clip: (await look(ref)).visibleFrame });
  }
  // activate(): the element's accessibility action (what a VoiceOver double tap does), for when a tap can't reach it
  async activate(opts = {}) {
    const e = await this._one('activate', { ...opts, visible: false });
    if (!internal.sending(`${this}.activate()`, () => native.ax.activate(e.ref))) {
      throw new Error(`activate: ${internal.describe(e)} has no accessibility action, so VoiceOver taps it: use tap()`);
    }
    await waitForIdle();
  }

  // action(name): one of the actions it has for VoiceOver, such as those of a row's swipe
  async action(name, opts) {
    const e = internal.withActions(await this._one('action', { ...opts, visible: false })), found = e.actions.filter(other => normalize(other) === normalize(name));
    if (found.length !== 1) {
      throw new Error(`action: ${internal.describe(e)} has ${found.length ? `${found.length} actions` : 'no action'} ${JSON.stringify(name)}`);
    }
    internal.sent(`${this}.action(${show(name)})`);
    native.ax.act(e.ref, found[0]);
    await internal.waitForInput(opts);
  }

  // ---- waiting for the one element this locator names, until it is ready for `action`; with reach, its tapPoint is then
  // where a touch gets to it (axtap.m); with front, its window is in front; ref: the one it named before
  async _one(action, { timeout: given, visible = true, enabled = true, stable = true, reach = false, front = reach, ref } = {}) {
    const timeout = given ?? defaults.timeout;
    let scrolls = 0, lastFrame, coveredSince, goneSince, raised = ref, place;
    const scroll = async e => {
      if (scrolls < 3 && native.ax.scrollIntoView(e.ref, scrolls > 0)) {
        scrolls++;
        await waitForIdle({ timeout: 1000 });
      }
      return scrolls ? ' (scrolling didn\'t help)' : '';
    };
    const r = await poll(async () => {
      let { elements, found } = await this._find();
      if (raised) {   // perhaps now in another place among the others: .nth() would give another one
        found = elements.filter(e => e.ref === raised);
        if (!found.length && place) {   // in a list whose elements have other refs at each look
          const e = elements.filter(e => internal.windowOf(e) === place.window)[place.at];
          found = e && internal.looks(e) === place.looks ? [e] : [];
        }
      }
      const { over, why } = !found.length && this._behind(elements) || {};
      if (why) {   // a popover the app may close itself, a menu only while it is just closing: for less than a second
        coveredSince ??= native.clock.uptime();
        return { done: over === 'menu' && given === undefined && native.clock.uptime() - coveredSince > 1000,
                 error: new Error(`${action}: ${this} is ${why}`) };
      }
      coveredSince = undefined;
      if (!found.length) {
        goneSince ??= native.clock.uptime();   // a moment, as SwiftUI can be making it anew
        const gone = given === undefined && this._isOfGoneRef(elements) && native.clock.uptime() - goneSince > 500;
        return { done: gone, elements, error: gone && new Error(`${action}: ${this._missing(elements)}`) };
      }
      goneSince = undefined;
      if (found.length > 1) {
        return { done: true, error: this._strictError(action, found) };
      }
      const e = found[0], aimed = reach && !(e.container && ['swipe', 'scrollToEnd'].includes(action));
      if (aimed && e.container && e.role !== 'window') {
        const inside = internal.inside(e), one = inside.find(e => e.role === 'button') ?? inside.find(e => !e.container);
        return { done: true, error: new Error(`${action}: ${internal.describe(e)} is what other elements are in: act on one of them, such as ${this}.${internal.locatorOf(one, inside)}`) };
      }
      if (visible && !e.visible) {
        return { done: false, why: `${internal.describe(e)} is off screen` + await scroll(e) };
      }
      if (enabled && e.disabled) {
        const ofMenuBar = e.role === 'menuitem' && native.ui.inMenu?.() === false;
        return { done: false, why: `${internal.describe(e)} is disabled` + (ofMenuBar ? ', and of the menu bar: no other menu is open' : '') };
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
      if (front && native.ax.raise?.(e.ref)) {
        const window = internal.windowOf(e);
        raised = e.ref;
        place = !internal.isOnPage(e) && { window, at: elements.filter(e => internal.windowOf(e) === window).indexOf(e), looks: internal.looks(e) };
        return { done: false, why: 'its window is coming to the front' };
      }
      if (aimed) {
        const p = await internal.tapPoint(e);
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
    throw new Error(`${action}: timed out after ${timeout} ms waiting for ${this}: ${r.elements ? this._missing(r.elements) : r.why}`);
  }

  async _edit(action, opts, e) {
    e ??= await this._one(action, { ...opts, reach: true });
    await this._focus(action, opts, e);
    if (await internal.isReadOnly(e)) {   // some are so until they get the focus
      throw new Error(`${action}: ${internal.describe(e)} is read-only`);
    }
  }
  async _focus(action, opts, e) {
    e ??= await this._one(action, { ...opts, reach: true });
    if (!isTextbox(e)) {
      throw new Error(`${action}: ${this} is ${internal.describe(e)}, not a text field` + (e.role === 'combobox' ? `. Tap it, then its ${native.ax.roles.find(role => role === 'menuitem') ?? 'button'}` : ''));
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
        const p = await internal.tapPoint(found[0]);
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

  // What nothing matches for, if the element is behind an open menu, popover or window: { over, why }.
  _behind(elements) {
    const kind = elements.flatMap(e => e.groups).find(g => ['menu', 'popover', 'sheet', 'dialog'].includes(g.kind))?.kind;
    const over = kind ?? (native.ax.windowHides() ? 'window' : undefined);
    const [e] = over ? this._select(internal.nodes(native.ax.collect(true, true))) : [];
    const beside = over === 'popover' && !native.ax.raise;   // on iOS only SwiftUI's takes Escape
    return e && { over, why: `${internal.describe(e)}, behind an open ${over}` +
      (over === 'menu' || over === 'popover' ? `. ${beside ? 'app.tap(x, y) beside it' : 'app.press("Escape")'} closes the ${over}` : '') };
  }
  _absent(elements) {
    return this._behind(elements)?.why ?? this._missing(elements);
  }

  _strictError(action, found) {
    return new Error(`${action}: ${this} matches ${found.length} elements; narrow it down (exact: true, .filter(), .first(), .nth(i)) ` +
                     `or use app.ref():${lines(found)}`);
  }

  _isOfGoneRef(elements) {
    const { ref, outer } = this._query;
    return ref ? !internal.withParts(elements).some(e => e.ref === ref) : outer?._isOfGoneRef(elements);
  }

  // Which link of a chain matches nothing, and what is like it where it was looked for.
  _missing(elements) {
    const { either, outer, ref, was } = this._query;
    if (either) {
      return either.map(locator => `${locator}: ${locator._missing(elements)}`).join('; ');
    }
    if (ref && this._isOfGoneRef(elements)) {
      return `${was} is gone: it left the screen, or a list or a web page made it anew. app.snapshot() has the new refs. ` +
        this._instead(elements, 'on screen');
    }
    if (!outer) {
      return this._within(elements) ?? `no element matches${this._suggestions(elements)}`;
    }
    const around = outer._select(elements), inside = around.flatMap(internal.inside);
    if (!around.length) {
      return `there is no ${outer}: ${outer._missing(elements)}`;
    }
    const it = internal.describe(around[0]) + (around.length > 1 ? ` and ${around.length - 1} more` : '');
    return inside.length ? this._within(elements) ?? `no element matches in ${it}${this._suggestions(inside, 'in it')}`
      : `nothing is inside ${it}. What follows it in app.snapshot() is beside it: name that by its #id or with app.ref("e12")`;
  }
  // That it is one of the other things to tap within an element, if it is.
  _within(elements) {
    const { outer } = this._query, among = outer ? outer._select(elements).flatMap(internal.inside) : elements;
    const [part] = this._own(internal.withParts(among)), e = among.find(({ parts }) => parts?.includes(part));
    return e && `${internal.describe(part)} is within ${internal.describe(e)}. ` +
      `Name both: app.${internal.locatorOf(e, elements)}.${internal.locatorOf(part, e.parts)}`;
  }
  // ". Similar: …" — elements whose name or identifier is close to what was asked for (any role), closest first.
  _suggestions(elements, where = 'on screen') {
    const { role, id } = this._query, text = id ?? this._query.text;
    if (typeof text !== 'string' || !text) {
      return `. ${this._instead(elements, where)}`;
    }
    const q = normalize(text).toLowerCase();
    const near = elements.map(e => {
      const name = normalize(id ? e.id : e.name).toLowerCase();
      const d = name.includes(q) || e.id.toLowerCase().includes(q) ? 0 : name ? Math.min(levenshtein(q, name), levenshtein(q, name.slice(0, q.length + 2))) : Infinity;
      return { e, d: d + (role && e.role !== role ? 0.5 : 0) };
    }).filter(c => c.d <= Math.max(2, q.length * 0.4)).sort((a, b) => a.d - b.d);
    const more = elements.some(e => e.groups.some(g => / of \d+ rows$/.test(g.note))) ? '. app.scrollTo(locator) finds a row further down in a list'
      : where === 'on screen' ? internal.beyond(elements).map(hint => ` ${hint}`).join('') : '';
    if (!near.length) {
      return `. Nothing ${where} has a similar ${id ? 'identifier' : 'name'}. ${this._instead(elements, where)}${more}`;
    }
    return `. Similar: ${near.slice(0, 5).map(c => internal.describe(c.e)).join(', ')}${more}`;
  }
  // The first elements there are, those of the same role or with an identifier if there are any: a snapshot for it would be
  // the next call. Those on screen come first, but an action scrolls to the others too.
  _instead(elements, where) {
    const { role, id } = this._query, same = elements.filter(e => id ? e.id && !e.container : e.role === role);
    const all = same.length ? same : elements.filter(e => !e.container), hidden = all.filter(e => !e.visible);
    const sorted = [...all.filter(e => e.visible), ...hidden];
    let n = 0, list = '';
    while (n < sorted.length && list.length < 400) {
      list += `${n ? ', ' : ''}${internal.describe(sorted[n++], 40)}`;
    }
    const look = `app.snapshot(${role === 'menuitem' ? '{ menuBar: true }' : hidden.length ? '{ all: true }' : ''})`;
    const what = same.length ? (id ? 'With an identifier' : 'Of that role') : where === 'on screen' ? 'There is' : 'In it';
    return `${what}: ${list || (native.ax.nothing?.() ?? 'nothing')}${n < sorted.length ? ` and ${sorted.length - n} more, see ${look}` : ''}`;
  }
}
Object.assign(internal, { Locator, lines, normalize });
internal.tap = (e, { what }) => internal.tapAt(...tapPoint(e), undefined, { what });
internal.pressPoint = (action, e, at) => pointIn(e, at);

// The ways to make a locator (app.getByRole and so on).
internal.locators = {
  // getByRole(role, { name, exact, selected, disabled }): roles as app.snapshot() shows them, also of its headers
  getByRole(role, { name, exact, selected, disabled } = {}) {
    role = role === 'searchfield' ? 'searchbox' : role;
    const { roles, containers } = native.ax;
    if (!roles.includes(role) && !containers.includes(role)) {
      throw new Error(`getByRole: there is no role ${show(role)}; the roles are ${roles.join(', ')}, and of what they are in ${containers.join(', ')}`);
    }
    return new Locator(`getByRole(${show(role)}${showOptions({ name, exact, selected, disabled })})`,
      els => els.filter(e => e.role === role && (name === undefined || matches(e.name, name, exact)) &&
                             (selected === undefined || e.selected === selected) && (disabled === undefined || e.disabled === disabled)),
      { role, text: name });
  },
  // getByText(text, { exact }): elements whose name (accessibility label) matches
  getByText(text, { exact } = {}) {
    return new Locator(`getByText(${show(text)}${showOptions({ exact })})`, els => els.filter(e => !e.container && e.role !== 'tooltip' && matches(e.name, text, exact)), { text });
  },
  // getByLabel(text, { exact }): controls (anything but text and headings) whose name matches
  getByLabel(text, { exact } = {}) {
    return new Locator(`getByLabel(${show(text)}${showOptions({ exact })})`,
      els => els.filter(e => !e.container && !['text', 'heading', 'tooltip'].includes(e.role) && matches(e.name, text, exact)), { text });
  },
  // getByPlaceholder(text, { exact }): empty text fields, whose value is their placeholder
  getByPlaceholder(text, { exact } = {}) {
    return new Locator(`getByPlaceholder(${show(text)}${showOptions({ exact })})`,
      els => els.filter(e => isTextbox(e) && (matches(e.value, text, exact) || matches(e.name, text, exact))), { text });
  },
  // getByTestId(id): the element with this accessibility identifier (a string, exactly, or a RegExp), on a web page with this `id` or else this test ID;
  // if there is none, what has it and elements in it
  getByTestId(id) {
    const ownId = e => e.domId ?? e.id, isIt = other => id instanceof RegExp ? new RegExp(id).test(other) : other === id;
    return new Locator(`getByTestId(${show(id)})`, els => {
      const own = new Set(els.filter(e => !e.container && isIt(ownId(e))).map(ownId));
      const found = els.filter(e => !e.container && (own.has(ownId(e)) || isIt(e.id) && !own.has(e.id)));
      wantsViews ||= !found.length;
      return found.length ? found : els.filter(e => e.container && e.id && isIt(e.id));
    }, { id });
  },
  // ref("e4"): the element a snapshot showed with that ref, or the one that took it over
  ref(ref) {
    const was = internal.lastSeen(ref);
    if (!was) {
      throw new Error(`ref: no element has had ref ${show(ref)}; refs come from app.snapshot()`);
    }
    return new Locator(`ref(${show(ref)})`, elements => {
      wantsViews ||= was.role === 'view';
      return internal.withParts(elements).filter(e => e.ref === ref);
    }, { role: was.role, ref, was: internal.describe({ ...was, ref, visible: true }) });
  },
};

for (const [name, make] of Object.entries(internal.locators)) {
  if (name !== 'ref') {
    Object.defineProperty(Locator.prototype, name, { value(...args) {
      return this._inside(make(...args));
    }, writable: true });
  }
}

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
