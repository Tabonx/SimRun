// snapshot.js — the accessibility elements, and the screen as text for agents (app.snapshot()):
//
//   navigationBar:
//     e1 button "Showcase"
//     e2 heading "Keyboard"
//   e3 textbox value="Type something…" focused
//   e4 button "Mark as done, Buy milk" #todo.3
//     e5 button "Buy milk"
//   (6 more off screen: app.snapshot({ all: true }) lists them)
//   (15 more rows below: app.scrollTo(locator) gets there)
//
// Elements come in reading order, inside the semantic containers they are in (navigation bar, tab bar, toolbar, list,
// table, landmark, labelled group, web view, alert, sheet). Below an element merged from several are the others of them that can be
// tapped (here e4 marks the task, e5 opens it). A ref names the same element in later snapshots; an element that
// replaces one that is gone (SwiftUI rebuilding a view, a page opened again) takes over its ref if nothing else looks like it.
//
// In a macOS app the outermost containers are its windows, and what is in a row of a list or a table is below it.

// What a ref was last seen as: ref -> { role, name, id, row, window }.
const seen = new Map();
const looks = e => `${e.role}\0${e.name}\0${e.id}`;
const signature = e => `${looks(e)}\0${e.row ?? ''}`;   // a row, what is in it, and a node of a web page are like no other
const windowOf = e => e.groups?.[0]?.window;
const isOnPage = e => e.groups.some(g => g.kind === 'webView');
const kin = e => e.id && `${e.role}\0${e.id}\0${e.row ?? ''}`;   // looks different but has the same identifier: "Mark as (not) done"
internal.lastSeen = ref => seen.get(ref);
Object.assign(internal, { looks, windowOf, isOnPage });

// Before the first look at the elements: turn on UIKit's accessibility support (axload.m). SwiftUI finishes its elements
// in a turn of the run loop after it is first asked for them, so the first look is over once two looks in a row, a frame
// apart, see the same elements (an app that has just launched gets a second to have any). Two looks don't count while
// the main thread is too busy to take the second one in time, for a second and a half at most. A runtime where UIKit
// has to load all of it by itself (ensure() is true) shows no sign of being done, and some elements come a second after
// the last bundle: then what is seen has to stay the same for 1.2 s.
let quiet = 0;
const turnOn = async () => {
  if (native.ax.ensure()) {
    quiet = 1200;
  }
  const start = native.clock.uptime(), pause = quiet ? 100 : 20;
  let last, since = start, busy = false;
  while (native.clock.uptime() - start < 8000) {
    const elements = native.ax.collect(), now = JSON.stringify([native.ax.bundleCount(), elements.map(looks)]);
    if (now !== last || busy) {
      last = now;
      since = native.clock.uptime();
    } else if (native.clock.uptime() - since >= quiet && (elements.length || native.clock.uptime() - start >= 1000)) {
      break;
    }
    const asleep = native.clock.uptime();
    await internal.sleep(pause);
    busy = native.clock.uptime() - asleep > pause + 60 && native.clock.uptime() - start < 1500;
  }
};
let on = false;
internal.ready = async () => {
  if (!on) {
    await turnOn();
    on = true;
  }
};

// The elements and, after each, the other tappable parts it was merged from.
internal.withParts = elements => elements.flatMap(e => [e, ...(e.parts ?? [])]);

// An element doesn't take over the ref of one in another window that is still open.
const takeOverRefs = fresh => {
  const old = new Map(), open = new Set(native.ax.open?.());
  const remade = Boolean(native.ax.open);   // AppKit makes the same ones anew for each look, in the same order; UIKit's can be others
  const free = (ref, e) => seen.get(ref).window === windowOf(e) || !open.has(seen.get(ref).window);
  for (const [ref, e] of seen) {
    for (const key of [signature(e), kin(e)]) {
      if (key) {
        old.has(key) ? old.get(key).push(ref) : old.set(key, [ref]);
      }
    }
  }
  for (const key of [signature, kin]) {
    const alike = Map.groupBy(fresh, key);
    for (const e of fresh) {
      const refs = (e.name || e.id) && !seen.has(e.ref) && old.get(key(e)) || [];
      if (!remade && (refs.length > 1 || alike.get(key(e)).length > 1)) {
        continue;   // which of them is it?
      }
      e.ref = refs.find(ref => free(ref, e) && native.ax.adopt(e.ref, ref)) ?? e.ref;
    }
  }
};

// Names elements that were made anew by the refs they had, and remembers what each looks like.
internal.noted = elements => {
  const all = internal.withParts(elements), fresh = all.filter(e => !seen.has(e.ref));
  if (fresh.length && seen.size) {
    takeOverRefs(fresh);
  }
  for (const e of all) {
    seen.set(e.ref, { role: e.role, name: e.name, id: e.id, row: e.row, window: windowOf(e) });
  }
  return elements;
};

// Every element, on screen or not (records as ax.m describes them), or of a macOS app the items of its menu bar;
// with `behind` also those that something modal hides. Call internal.ready() first.
internal.collect = async ({ menuBar = false, behind = false } = {}) => {
  let elements = menuBar ? native.ax.menuBar() : native.ax.collect(behind);
  if (!menuBar && await new Promise(resolve => native.ax.refresh(internal.webpageSource, () => resolve(true)) || resolve(false))) {
    elements = native.ax.collect(behind);
  }
  return internal.noted(elements);
};

// What a locator looks through: the elements in reading order, and before what is in it each container, as a record like
// theirs. internal.inside(e): what a snapshot shows indented below e.
const contents = new WeakMap();
internal.inside = e => contents.get(e) ?? [];
internal.nodes = elements => {
  const nodes = [], containers = new Map();
  let last, above = [];   // the container of the element before, and the elements there that the next one may be below
  const add = (e, around) => {
    around.forEach(outer => contents.get(outer).push(e));
    contents.set(e, [...(e.parts ?? [])]);
    nodes.push(e);
  };
  for (const e of elements) {
    const around = [], views = e.views?.filter(({ id }) => id !== e.id);   // but one whose only element goes by its identifier
    const outer = views ? [...views, ...e.groups.map((g, depth) => ({ ...g, depth }))].sort((a, b) => a.depth - b.depth) : e.groups;
    for (const { ref, kind, name, id = '', help, row, frame, visibleFrame, depth = around.length } of outer) {
      if (!containers.has(ref)) {
        containers.set(ref, { ref, role: kind, name, help, value: '', id, row, traits: [], selected: false, disabled: false, focused: false, frame, visibleFrame,
                              visible: kind === 'menu' || (visibleFrame.width >= 1 && visibleFrame.height >= 1), groups: e.groups.slice(0, depth), container: true });
        add(containers.get(ref), around);
      }
      around.push(containers.get(ref));
    }
    above = last === around.at(-1) ? above.filter(({ depth = 0 }) => depth < (e.depth ?? 0)) : [];
    last = around.at(-1);
    if (native.ax.containers.includes(e.role)) {   // a window with nothing in it, but perhaps with a popover
      if (containers.has(e.ref)) {
        continue;
      }
      containers.set(e.ref, e);
    }
    add(e, [...around, ...above]);
    above.push(e);
  }
  for (const { ref, role, name, id, row, groups } of containers.values()) {
    seen.set(ref, { role, name, id, row, window: groups[0]?.window });
  }
  return nodes;
};
internal.textOf = e => e.container ? internal.inside(e).filter(e => !e.container).map(e => e.name).filter(Boolean).join(' ') : e.name;

const truncate = (s, n) => s.length > n ? s.slice(0, n - 1) + '…' : s;
const quote = (s, most = 160) => JSON.stringify(truncate(s.replace(/\s+/g, ' ').trim(), most));

const helpOf = ({ help, name }, most) => help && help !== name ? ` help=${quote(help, most)}` : '';

const actionsOf = ({ actions }) => actions?.length ? ` actions=${quote(actions.join(', '), Infinity)}` : '';

// SwiftUI makes them anew each time, which takes long in a list: only for what is shown or asked for, not for each look of a locator.
internal.withActions = e => Object.assign(e, { actions: native.ax.actions(e.ref) });

// Without those that have a line of their own, as a part, and those of the row's swipe, which all in it repeat.
const withOwnActions = elements => {
  const containers = new Map();
  let row;
  return elements.map(e => {
    const groups = e.groups.map(g => containers.get(g.ref) ?? containers.set(g.ref, internal.withActions({ ...g })).get(g.ref));
    const { actions } = internal.withActions(e), said = (e.parts ?? []).map(part => part.name);
    row = e.role === 'row' ? e : row && e.depth > row.depth ? row : undefined;
    if (row && row !== e && actions.length) {
      said.push(...native.ax.actions(row.ref, true));
    }
    return { ...e, groups, actions: actions.filter(name => !said.includes(name)) };
  });
};

// One element as a snapshot line (without indentation): ref role "name" value help actions shortcut #id states.
internal.describe = (e, most) => {
  let s = `${e.ref} ${e.role}`;
  if (e.name) {
    s += ` ${quote(e.name, most)}`;
  }
  if (e.value) {
    s += ` value=${quote(e.value, most)}`;
  }
  s += helpOf(e, most);
  s += actionsOf(e);
  if (e.shortcut) {
    s += ` shortcut=${e.shortcut}`;
  }
  if (e.id) {
    s += ` #${/\s/.test(e.id) ? JSON.stringify(e.id) : e.id}`;
  }
  for (const state of ['selected', 'disabled', 'focused']) {
    if (e[state]) {
      s += ` ${state}`;
    }
  }
  if (!e.visible) {
    s += ' offscreen';
  }
  return s;
};

const groupLine = g => `${g.kind}${g.name ? ` ${quote(g.name)}` : ''}${helpOf(g)}${actionsOf(g)}${g.note ? ` (${g.note})` : ''}:`;

// Elements as lines, below the headers of the groups they are in. line(e) is an element's text, or null to leave it out.
const layOut = (elements, line) => {
  const lines = [];
  let open = [];   // the groups whose header lines have been written, outermost first
  for (const e of elements) {
    const own = [e, ...(e.parts ?? [])].map((x, i) => [line(x), (e.depth ?? 0) + (i ? 1 : 0)]).filter(([text]) => text !== null);
    if (!own.length) {
      continue;
    }
    let common = 0;
    while (common < open.length && common < e.groups.length && open[common].ref === e.groups[common].ref) {
      common++;
    }
    open = open.slice(0, common);
    for (const g of e.groups.slice(common)) {
      lines.push('  '.repeat(open.length) + groupLine(g));
      open.push(g);
    }
    lines.push(...own.map(([text, deeper]) => '  '.repeat(open.length + deeper) + text));
  }
  return lines;
};

// ["e1", "e2", "e3", "e7"] -> "e1-e3 e7"
const refRanges = refs => {
  const runs = [];
  for (const n of refs.map(ref => +ref.slice(1)).sort((a, b) => a - b)) {
    const run = runs[runs.length - 1];
    if (run && run[1] === n - 1) {
      run[1] = n;
    } else {
      runs.push([n, n]);
    }
  }
  return runs.map(([a, b]) => a === b ? `e${a}` : `e${a}-e${b}`).join(' ');
};

// Where the screen scrolls on past all elements there are: the far rows of a list don't exist yet.
const MARGIN = 60;   // points without an element that are no sign of more
internal.beyond = elements => {
  const area = native.ui.beyond();
  if (!area) {
    return [];
  }
  const besides = ({ visible, visibleFrame: f }) => visible && (f.y >= area.seenBottom || f.y + f.height <= area.seenTop);   // like a button below the list
  const frames = elements.filter(e => !besides(e)).map(e => e.frame).filter(f => f.x < area.right && f.x + f.width > area.left);
  const below = Math.min(area.below, area.bottom - Math.max(...frames.map(f => f.y + f.height)));
  const above = Math.min(area.above, Math.min(...frames.map(f => f.y)) - area.top);
  const hint = (points, rows, where, options) => !rows && points <= MARGIN ? []
    : [`(${rows ? `${rows} more row${rows > 1 ? 's' : ''} ${where}` : `it scrolls on ${where}, past what is listed`}: app.scrollTo(locator${options}) gets there)`];
  return [...hint(below, area.rowsBelow, 'below', ''), ...hint(above, area.rowsAbove, 'above', ', { edge: "top" }')];
};

let before;   // the last snapshot: its elements, and ref -> line
let whole;    // that one's text and `all`; undefined if it was only a diff

// The order and the groups of those elements that are in `lines` too.
const structure = (elements, lines) => layOut(elements, e => lines.has(e.ref) ? e.ref : null).join('\n');

// diff: only what is new (+) or different (~) since the last snapshot and which refs are gone, unless the whole screen is
// shorter or what stayed has another order or other groups. While a page is being pushed or presented its elements are
// half there: that is waited for.
internal.snapshot = async ({ all = false, diff = false, menuBar = false } = {}) => {
  if (menuBar) {
    if (!native.ax.menuBar) {
      throw new TypeError('snapshot: only a macOS app has a menuBar');
    }
    await internal.ready();
    return layOut(await internal.collect({ menuBar }), internal.describe).join('\n') || '(no menu bar)';
  }
  await internal.poll(async () => ({ done: !native.ui.transitioning() && !native.ui.handlingInput() }), 2000, 16);
  let elements = await internal.collect();
  // at most 50 times: one that loads itself again and again is empty for a moment each time
  for (let i = 0; i < 50 && await new Promise(resolve => native.web.filling(() => resolve(true)) || resolve(false)); i++) {
    elements = await internal.collect();
  }
  const onScreen = e => e.visible && { ...e, parts: e.parts?.filter(part => part.visible) };
  const shown = withOwnActions(all ? elements : elements.map(onScreen).filter(Boolean));
  const now = new Map(internal.withParts(shown).map(e => [e.ref, internal.describe(e)]));
  const { shown: last, lines: old } = before ?? {};
  before = { shown, lines: now };
  const lines = layOut(shown, e => now.get(e.ref));
  if (!lines.length) {
    lines.push(native.ax.nothing?.() ?? (elements.length ? '(nothing accessible on screen)' : '(no accessibility elements)'));
  }
  const hidden = elements.length - shown.length;
  if (hidden) {
    lines.push(`(${hidden} more off screen: app.snapshot({ all: true }) lists them)`);
  }
  lines.push(...internal.beyond(elements));
  const full = lines.join('\n');
  whole = { text: full, all };
  if (!diff || !old || structure(last, now) !== structure(shown, old)) {
    return full;
  }
  const changes = layOut(shown, e => {
    const line = now.get(e.ref), was = old.get(e.ref);
    return line === was ? null : `${was === undefined ? '+' : '~'} ${line}`;
  });
  const gone = [...old.keys()].filter(ref => !now.has(ref));
  if (gone.length) {
    changes.push(`no longer on screen: ${refRanges(gone)}`);
  }
  const text = changes.join('\n') || '(no change)';
  if (text.length >= full.length) {
    return full;
  }
  whole = undefined;
  return text;
};

// The last snapshot if it is in what a script prints.
internal.printedSnapshot = text => whole && text.includes(whole.text) ? whole : undefined;

// --snapshot: the screen once the UI has settled after a script. If the script has printed the last snapshot itself, only
// what has changed since, or undefined.
internal.afterScript = async printed => {
  await internal.waitForSnapshot();
  if (!printed || printed !== whole) {
    return internal.snapshot();
  }
  const text = await internal.snapshot({ all: whole.all, diff: true });
  return whole ? text : text === '(no change)' ? undefined : `(what has changed since the snapshot that the script printed)\n${text}`;
};
