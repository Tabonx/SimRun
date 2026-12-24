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

// A value as `simrun eval` prints it: strings as they are, undefined as nothing, the rest as JSON.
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

// A value for `simrun eval --json`: always JSON.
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

// Calls probe() every `interval` ms until it returns { done: true, … } or `timeout` ms have passed; returns its last
// answer either way (callers say what was being waited for when it isn't done).
internal.poll = async (probe, timeout, interval = 60) => {
  // the first look at the elements in an app loads its accessibility support (seconds, once): not part of the wait
  if (internal.ready) {
    await internal.ready();
  }
  const deadline = native.clock.uptime() + timeout;
  for (;;) {
    const r = await probe();
    if (r.done || native.clock.uptime() >= deadline) {
      return r;
    }
    await sleep(interval);
  }
};

// Resolves once no frame has been presented and no request been under way for `quiet` ms (true), or after `timeout` ms of
// an ever-changing screen, such as a spinner (false). Time the main thread spends blocked doesn't count as quiet: a tap
// that pushes a page can stall it for half a second building the page before the first frame of the transition.
// A presentation or push that is still running isn't quiet either: UIKit drops the touches.
// Requests are seen in an app launched with a network option, or once a script has routed one.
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
// Since when the screen has stood still, and the frame it shows, unless a script may have changed something since: then a
// look at it (afterScript) needs no quiet of its own.
let still;
internal.stir = () => {
  still = undefined;
};
const quietened = async ({ quiet = 100, timeout = 2000, resume = false } = {}) => {
  let last = native.ui.frameCount();
  if (last < 0) {   // no frame count to go by
    await sleep(quiet);
    return true;
  }
  const start = native.clock.uptime();
  let since = resume && !native.clock.own && still?.frame === last ? still.since : start, tick = start;
  while (native.clock.uptime() - start < timeout) {
    await sleep(16);
    const now = native.clock.uptime(), n = native.ui.frameCount();
    if (n !== last || now - tick > 50 || native.ui.transitioning() || native.network.inFlight()) {   // drawing, or the main thread was busy
      last = n;
      since = now;
    } else if (now - since >= quiet) {
      still = { since, frame: n };
      return true;
    }
    tick = now;
  }
  return false;
};

// A tap at scene points: finger down, up `hold` ms later.
internal.tapAt = async (x, y, hold = 50) => {
  internal.stir();
  native.ui.touch(0, 1, x, y);
  await sleep(hold);
  native.ui.touch(0, 3, x, y);
};

// The Digital Crown turned as a scroll of `delta` points would turn it (> 0: down), over `duration` ms; watchOS only.
internal.crown = async (delta, duration = 300) => {
  const steps = Math.max(1, Math.round(duration / 16));
  for (let i = 0; i < steps; i++) {
    if (!native.ui.crown(-delta / steps)) {
      throw new Error('app.crown: only a watchOS app has a Digital Crown');
    }
    await sleep(duration / steps);
  }
};

// A drag from (x0, y0) to (x1, y1) over `duration` ms; the finger then rests for `rest` ms, so that a list stops with it.
internal.swipe = async (x0, y0, x1, y1, duration = 300, rest = 0) => {
  internal.stir();
  const steps = Math.max(2, Math.round(duration / 16));
  native.ui.touch(0, 1, x0, y0);
  for (let i = 1; i <= steps; i++) {
    await sleep(duration / steps);
    native.ui.touch(0, 2, x0 + (x1 - x0) * i / steps, y0 + (y1 - y0) * i / steps);
  }
  if (rest) {
    await sleep(rest);
    native.ui.touch(0, 2, x1, y1);
  }
  native.ui.touch(0, 3, x1, y1);
};
