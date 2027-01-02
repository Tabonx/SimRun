// core.js — what the other modules share: formatting values and errors, waiting, defaults.
// (Each module is the body of `function (native, internal)`; see context.m.)

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
internal.sleep = sleep;
internal.defaults = { timeout: 5000 };

// An Objective-C object from objc.send() is a JavaScriptCore wrapper: neither a plain object nor an array.
const isPlain = v => {
  const p = Object.getPrototypeOf(v);
  return p === null || p === Object.prototype || p === Array.prototype;
};
const jsonReplacer = (key, v) => {
  if (v && typeof v === 'object') {
    if (internal.Locator && v instanceof internal.Locator) {
      return v.toString();
    }
    if (!isPlain(v)) {
      const d = native.objc.describe(v);
      if (d) {
        return d;
      }
    }
  }
  return v;
};

// A value as `skyroom eval` prints it: strings as they are, undefined as nothing, the rest as JSON.
internal.formatValue = v => {
  if (v === undefined) {
    return '';
  }
  if (typeof v === 'string') {
    return v;
  }
  if (typeof v === 'function') {
    return v.toString();
  }
  if (v instanceof Promise) {
    return '[a promise: await it for its value]';
  }
  try {
    const s = JSON.stringify(v, jsonReplacer, 2);
    if (s !== undefined) {
      return s;
    }
  } catch (e) {}
  return String(v);
};

// A value for `skyroom eval --json`: always JSON.
internal.formatJSON = v => {
  try {
    return JSON.stringify(v, jsonReplacer) ?? 'null';
  } catch (e) {   // a cycle, a BigInt
    return JSON.stringify(String(v));
  }
};

// Where in the script an error comes from, innermost first: "script.js:3:12", "f (script.js:3:12)".
internal.scriptFrames = e => {
  const { prefix } = internal.run;
  const at = (l, c) => `script.js:${l}` + (c === undefined ? '' : `:${l == 1 ? c - prefix : c}`);
  const frames = String(e.stack || '').split('\n')
    .map(f => f.match(/^(.*?)@?script\.js:(\d+):(\d+)$/)).filter(m => m)
    .map(([, fn, l, c]) => fn ? `${fn} (${at(l, +c)})` : at(l, +c));
  if (!frames.length && e.line && e.sourceURL === 'script.js') {
    frames.push(at(e.line, e.column));
  }
  return frames;
};

// " (it is app.waitForIdle)", when a script left out whose a name is or took another case for it.
const owner = e => {
  const [, name] = e instanceof ReferenceError && /variable: (\w+)/.exec(e.message) || [];
  if (!name) {
    return '';
  }
  const like = Object.getOwnPropertyNames(globalThis).filter(key => key.toLowerCase() === name.toLowerCase());
  const { app, system, web } = globalThis;
  const owned = Object.entries({ app, 'app.ax': app.ax, 'app.clock': app.clock, system, web }).filter(([, o]) => Object.hasOwn(o, name));
  const found = [...like, ...owned.map(([o]) => `${o}.${name}`)];
  return found.length ? ` (it is ${found.join(' or ')})` : '';
};

// What an exception says: the error and where it came from in the script (the API's own frames are left out), or what
// was thrown.
internal.formatError = e => {
  if (!(e instanceof Error)) {
    return `Uncaught ${internal.formatValue(e)}`;
  }
  return [String(e) + owner(e), ...internal.scriptFrames(e).map(f => `    at ${f}`)].join('\n');
};

internal.milliseconds = timeout => {
  if (typeof timeout !== 'number') {
    throw new TypeError(`a timeout is a number of ms, not ${internal.formatJSON(timeout)}`);
  }
};

// Calls probe() every `interval` ms until it returns { done: true, … } or `timeout` ms have passed; returns its last
// answer either way (callers say what was being waited for when it isn't done). Of several intervals the last one repeats.
internal.poll = async (probe, timeout, interval = 60, leastLooks = 5) => {
  const intervals = [interval].flat();
  const pause = left => {
    const ms = intervals.length > 1 ? intervals.shift() : intervals[0];
    return left > 0 ? Math.min(ms, left) : ms;
  };
  internal.milliseconds(timeout);
  // the first look at the elements in an app loads its accessibility support (seconds, once): not part of the wait
  if (internal.ready) {
    await internal.ready();
  }
  const deadline = native.clock.uptime() + timeout;
  const patience = native.clock.real?.() + timeout;
  // the app may block the main thread for all of that time, as the first keyboard does: what it did then shows only later
  let r, looks = Math.min(leastLooks, timeout / intervals[0]);
  while (!(r = await probe()).done && (--looks > 0 || native.clock.uptime() < deadline)) {
    await sleep(pause(deadline - native.clock.uptime()));
  }
  // A clock that jumps can be there long before what comes from outside the app, a web page for one: it gets as much time
  // of the Mac's.
  while (!r.done && native.clock.own && native.clock.rate() === 1 && native.clock.real() < patience) {
    await new Promise(resolve => native.clock.waitReal(pause(patience - native.clock.real()), resolve));
    r = await probe();
  }
  return r;
};

// Resolves once no frame has been presented and no request been under way for `quiet` ms (true), or after `timeout` ms of
// an ever-changing screen, such as a spinner (false). Time the main thread spends blocked doesn't count as quiet: a tap
// that pushes a page can stall it for half a second building the page before the first frame of the transition.
// A presentation or push that is still running isn't quiet either: UIKit drops the touches.
internal.waitForIdle = async options => {
  const idle = await quietened(options);
  if (native.clock.own && native.clock.rate() === 0) {
    // What comes from outside the app, a web view's processes for one, comes when it likes and may hold up the last
    // frame. On to a round time, so that what the script does next still falls on the same frame in each run.
    await sleep(ROUND - native.clock.uptime() % ROUND);
  }
  return idle;
};
const ROUND = 500;
// Since when the screen has stood still, the frame it shows and, after a wait for an input, when the first new frame came;
// unless a script may have changed something since: then a look at it (afterScript) needs no quiet of its own.
let still;
internal.stir = () => {
  still = undefined;
};
// After an input the frames of an animation don't count for long: `patience` ms after the first new one the wait is over,
// unless a transition or a request asks for a still picture. A look at the screen is more patient than the next action, to
// have in it what the app does a moment later.
// But it never ends before the app has handled the input: a key's letter comes only once the keyboard's daemon has answered.
// Only a longer `timeout` counts here: a short one asks whether the element is there, and the input is made by now.
internal.waitForInput = async ({ timeout = 0 } = {}) => {
  const settle = () => native.clock.own ? internal.waitForIdle() : quietened({}, 100);
  if (await settle() || !native.ui.handlingInput()) {
    return;
  }
  const limit = Math.max(timeout, internal.defaults.timeout);
  if (!(await internal.poll(() => ({ done: !native.ui.handlingInput() }), limit, 16)).done) {
    throw new Error(`the app is still handling the input after ${limit} ms`);
  }
  await settle();
};
internal.waitForLook = () => still?.shown ? quietened({ resume: true }, 300) : undefined;
internal.waitForSnapshot = () => internal.waitForLook() ?? internal.waitForIdle({ resume: true });
const quietened = async ({ quiet = 100, timeout = 2000, resume = false } = {}, patience = Infinity) => {
  const first = native.ui.changeCount();
  if (first < 0) {   // no frame count to go by
    await sleep(quiet);
    return true;
  }
  const start = native.clock.uptime(), before = resume && !native.clock.own ? still : undefined;
  let since = before?.frame === first ? before.since : start, shown = before?.shown, tick = start, last = first;
  while (native.clock.uptime() - start < timeout) {
    await sleep(16);
    const now = native.clock.uptime(), n = native.ui.changeCount();
    if (native.ui.transitioning() || native.network.inFlight()) {
      patience = Infinity;
      since = now;
    }
    if (n !== last) {
      since = now;
      shown ??= now;
    }
    if (now - tick > 50 || native.ui.handlingInput()) {
      since = now;
      shown &&= now;
    }
    if (now - since >= quiet || now - shown >= patience) {
      still = { since, frame: n, shown: patience < Infinity ? shown : undefined };
      return true;
    }
    last = n;
    tick = now;
  }
  return false;
};

const points = (...numbers) => {
  if (!numbers.every(Number.isFinite)) {
    throw new TypeError(`a touch takes points on the screen, not ${numbers.map(internal.formatJSON).join(', ')}. An element is tapped with app.getByText("Save").tap()`);
  }
};

// Waits out an animation in which UIKit drops a touch at (x, y), and for a while a gesture that isn't ready for another.
const touchable = async (x, y, pulls = false) => {
  const free = () => ({ done: !native.ui.dropsTouch(x, y, pulls) });
  if (!free().done && !(await internal.poll(free, internal.defaults.timeout, 16)).done) {
    throw new Error(`UIKit drops a touch at (${x}, ${y}) while what is there is animated without .allowUserInteraction`);
  }
  await internal.poll(() => ({ done: !native.ui.endsGesture(x, y) }), 1000, 16);
};

// Notes that an action has reached the app, to be told if the script fails: whoever runs it again would repeat it. `what` is the call as
// the script has it, but never the text typed, which may be a password: that is "(…)", once for all that is typed in a row, as its count
// would tell the length. Nothing for what a second run doesn't repeat, such as a scroll. Tells whether it is a new one.
internal.sent = what => {
  const { run } = internal, isNew = !!what && !(what === run.sent && what.endsWith('(…)'));
  if (isNew) {
    run.sent = what;
    native.sent(what, true);
  }
  return isNew;
};
// The same for act(), which tells whether the app took it, and in which the app can crash or hang.
internal.sending = (what, act) => {
  const isNew = internal.sent(what), took = act();
  if (isNew && !took) {
    internal.run.sent = undefined;
    native.sent(what, false);
  }
  return took;
};

// A tap at scene points: finger down, up `hold` ms later. Tells whether SpringBoard took it.
internal.tapAt = async (x, y, hold = 50, { what } = {}) => {
  points(x, y);
  await touchable(x, y);
  const springBoards = native.ui.springBoardIsAt(x, y);
  internal.stir();
  internal.sent(what);
  native.ui.touch(0, 1, x, y);
  await sleep(hold);
  native.ui.touch(0, 3, x, y);
  return springBoards;
};

// The steps of a drag along `way`, which is [x0, y0, x1, y1, …], each at a part of the stretch that `ease` makes of its time.
internal.along = function* (way, steps, ease = part => part) {
  for (let to = 2; to < way.length; to += 2) {
    const [x0, y0, x1, y1] = way.slice(to - 2);
    for (let i = 1; i <= steps; i++) {
      const part = ease(i / steps);
      yield [x0 + (x1 - x0) * part, y0 + (y1 - y0) * part];
    }
  }
};

// A drag through the points of `way`, over `duration` ms from each to the next. After a press of `hold` ms it leaves fast, before a
// context menu opens, and arrives slowly, for what it carries to follow.
internal.swipe = async (way, duration = 300, hold = 0, what) => {
  points(...way);
  const [x0, y0, x1, y1] = way;
  await touchable(x0, y0, y1 - y0 > Math.abs(x1 - x0));
  internal.stir();
  const steps = Math.max(2, Math.round(duration / 16));
  internal.sent(what);
  native.ui.touch(0, 1, x0, y0);
  await (hold && sleep(hold));
  for (const [x, y] of internal.along(way, steps, hold ? part => 1 - (1 - part) ** 3 : undefined)) {
    await sleep(duration / steps);
    native.ui.touch(0, 2, x, y);
  }
  native.ui.touch(0, 3, ...way.slice(-2));
};

// Where app.scrollTo looks for its element: points, each with the edge to go to.
internal.scrollable = () => {
  const { width, height } = native.ui.screen();
  return [[width / 2, height / 2]];
};

// Scrolls what a finger at (x, y) would to its end. By pages first, each drawn, so that every row of a lazy list appears as
// it does under a finger, and more is loaded where the app loads it on the way. The last stretch is a real swipe, which
// leaves the bars as a finger does, unless it would turn the wheel of a picker. Stops before the end once `until`, asked
// after each page, says so. Resolves to false if the end still moves away, or requests still run there, after `timeout` ms.
internal.scrollToEnd = async (x, y, { edge = 'bottom', timeout = 10000, until, spot = native.ui.spot?.(x, y) } = {}) => {
  const direction = { top: [0, 1], left: [1, 0], bottom: [0, -1], right: [-1, 0] }[edge];
  if (!direction) {
    throw new Error(`scrollToEnd: edge is "top", "left", "bottom" or "right", not ${internal.formatJSON(edge)}`);
  }
  internal.milliseconds(timeout);
  const deadline = native.clock.uptime() + timeout;
  let ended = false;
  while (ended || native.clock.uptime() < deadline) {   // it takes another look to tell that it is the end
    if (until && await until()) {
      return true;
    }
    const at = native.ui.scroll(x, y, edge, spot);
    if (!at) {
      throw new Error(`scrollToEnd: nothing at (${x}, ${y}) scrolls`);
    }
    if (at.left === 0) {
      if (ended) {
        return true;
      }
      const loading = native.network.inFlight();   // what comes may go on below
      ended = await internal.waitForIdle() || !(loading || native.network.inFlight());
      continue;
    }
    ended = false;
    if (at.left > at.reserve) {
      await (until ? internal.waitForIdle() : sleep(32));
      continue;
    }
    await internal.waitForIdle();
    const { left, reserve } = native.ui.scroll(x, y, edge, spot) ?? at;
    if (left > 0 && left <= reserve) {
      const by = left / 2 + 20, from = [x - direction[0] * by, y - direction[1] * by];
      if (native.ui.onWheel(...from)) {
        native.ui.scroll(x, y, edge, true);
      } else {
        await internal.swipe([...from, x + direction[0] * by, y + direction[1] * by], 100);
      }
      await internal.waitForIdle();
    }
  }
  return false;
};
