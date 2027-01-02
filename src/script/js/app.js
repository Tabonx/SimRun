// app.js — the globals scripts see: app, expect, objc, sleep and performance (plus setTimeout, clearTimeout and console
// from context.m). They can't be reassigned, so a script can't break the next one by accident.

const { locators, waitForIdle, defaults } = internal;

internal.ask = (action, what) => new Promise((resolve, reject) => {
  native.ask(what, answer => answer.error ? reject(new Error(`${action}: ${answer.error}`)) : resolve(answer));
});

internal.screenshot = async ({ path, clip, scale, ...rest } = {}) => {
  const part = clip && [clip.x, clip.y, clip.width, clip.height];
  if (typeof path !== 'string' || Object.keys(rest).length || (clip !== undefined && !part?.every(Number.isFinite)) || (scale !== undefined && !(Number.isFinite(scale) && scale > 0))) {
    throw new TypeError('screenshot takes { path: "screen.png" }, clip: { x, y, width, height } in points for a part of the screen, and scale: 1 for one pixel per point');
  }
  if (!await waitForIdle()) {
    internal.run.warnings.push(`the screen hadn't come to rest when ${path} was taken`);
  }
  const options = { ...(part && { clip: `{{${part[0]}, ${part[1]}}, {${part[2]}, ${part[3]}}}` }), ...(scale && { scale }) };
  return (await internal.ask('screenshot', { path, ...options })).path;
};

const app = Object.freeze(internal.named(internal.trackAll({
  // finding elements (locator.js)
  getByRole: (role, options) => locators.getByRole(role, options),
  getByText: (text, options) => locators.getByText(text, options),
  getByLabel: (text, options) => locators.getByLabel(text, options),
  getByTestId: id => locators.getByTestId(id),
  ref: ref => locators.ref(ref),
  // the screen as text, with refs (snapshot.js); await it
  snapshot: async options => {
    await internal.waitForLook();
    return internal.snapshot(options);
  },

  // input at scene points, and keys; each resolves once the UI has settled, touches with `settle: false` when the finger is up
  tap: async (x, y, { settle = true } = {}) => {
    const springBoards = await internal.tapAt(x, y, undefined, { what: `app.tap(${x}, ${y})` });
    await (settle && (springBoards ? waitForIdle() : internal.waitForInput()));
  },
  longPress: async (x, y, { duration = 800, settle = true } = {}) => {
    await internal.tapAt(x, y, duration, { what: `app.longPress(${x}, ${y})` });
    await (settle && waitForIdle());
  },
  // swipe(x0, y0, x1, y1, …, { duration }): through all of the points, in `duration` ms from each to the next
  swipe: async (...way) => {
    const { duration = 300, settle = true } = typeof way.at(-1) === 'number' ? {} : way.pop() ?? {};
    if (way.length < 4 || way.length % 2) {
      throw new TypeError(`app.swipe takes points on the screen, two or more as x0, y0, x1, y1, not ${internal.formatJSON(way)}`);
    }
    await internal.swipe(way, duration, undefined, `app.swipe(${way.join(', ')})`);
    await (settle && waitForIdle());
  },
  // scrollToEnd({ edge, timeout }): what is in the middle of the screen, to its end (true), however much loads on the way
  scrollToEnd: options => {
    const [[x, y, , spot]] = internal.scrollable();
    return internal.scrollToEnd(x, y, { ...options, spot });
  },
  // scrollTo(locator, { edge, timeout }): the same, but only until the element is there: far rows of a list don't exist yet
  scrollTo: async (target, { edge, timeout = 30000 } = {}) => {
    if (!(target instanceof internal.Locator)) {
      throw new TypeError('scrollTo takes a locator; app.scrollToEnd goes to the end');
    }
    const locator = target.first();
    let reached, within;
    const until = async () => {
      const { elements, found } = await locator._find();
      within = locator._within(elements) ?? within;
      return found.length;
    };
    for (const [x, y, to, spot] of await until() ? [] : internal.scrollable()) {
      reached = await internal.scrollToEnd(x, y, { edge: edge ?? to, timeout, until, spot });
      if (!reached || await locator.count()) {
        break;
      }
    }
    if (!await locator.count()) {
      const why = reached ? `isn't on the way to the ${edge ?? 'end'}` : `didn't appear within ${timeout} ms`;
      const where = reached ? internal.ofWhat ?? (edge ? '' : '. { edge: "top" } looks above') : '';
      throw new Error(`scrollTo: ${locator} ${why}${where}${within ? `. ${within}` : ''}`);
    }
    await locator.scrollIntoView();
  },
  type: async text => {
    await internal.type('type', text, 'app.type(…)');
    await internal.waitForInput();
  },
  press: async key => {
    internal.press(key, 'app');
    await internal.waitForInput();
  },

  // what the Simulator's menus switch, e.g. set({ appearance: 'dark', 'text-size': 'accessibility3' }); 'default' undoes one
  set: async changes => {
    native.settings.set(changes);
    await waitForIdle({ timeout: 2000 });
    if (changes.orientation && native.settings.stays()) {
      await internal.sleep(1000);   // an app can turn itself once it has seen the device turn
      const stays = native.settings.stays();
      return stays ? `this app stays in ${stays.replaceAll('-', ' ')}: it doesn't support the orientation` : undefined;
    }
  },
  settings: () => native.settings.get(),

  // waitForIdle({ quiet, timeout }): until no frame has been drawn for `quiet` ms (true), or `timeout` ms (false)
  waitForIdle: options => waitForIdle(options),
  // screenshot({ path, clip, scale }): the screen once it has settled, or the part { x, y, width, height } of it, into a PNG
  // with `scale` pixels per point; a relative path is relative to skyroom's directory
  screenshot: options => internal.screenshot(options),
  // audit(): what is surely wrong with what is on the screen, a line for each, [] if nothing is (audit.js)
  audit: () => internal.audit(),
  // the screen in points: { width, height, scale }
  screen: () => native.ui.screen(),
  // how long actions, waitFor and expect wait (ms; 5000 to start with)
  setDefaultTimeout: ms => {
    internal.milliseconds(ms);
    defaults.timeout = ms;
  },

  // what's underneath: the accessibility elements as records, the raw accessibility tree, the view hierarchy
  ax: Object.freeze(internal.trackAll({
    elements: async ({ all = false } = {}) => {
      await internal.ready();
      return (await internal.collect()).filter(e => all || e.visible);
    },
    // those at a point, covered ones too, the smallest first, or without one all on the screen in reading order, each with
    // the locator that finds it
    at: async (x, y) => {
      await internal.ready();
      const elements = await internal.collect(), area = ({ visibleFrame: f }) => f.width * f.height;
      const seen = internal.withParts(elements).filter(e => e.visible);
      return (x === undefined ? seen : seen.filter(({ visibleFrame: f }) => x >= f.x && x < f.x + f.width && y >= f.y && y < f.y + f.height)
        .sort((a, b) => area(a) - area(b)))
        .map(e => ({ ...e, font: native.ax.font?.(e.ref, e.name), locator: `app.${internal.locatorOf(e, elements)}` }));
    },
    tree: async ({ all = false } = {}) => {
      await internal.ready();
      return native.ax.tree(!!all);
    },
  }, 'app.ax')),
  views: () => native.ui.views(),
  // the app's HTTP requests (network.js)
  route: internal.network.route,
  unroute: internal.network.unroute,
  network: Object.freeze(internal.trackAll(internal.network.api, 'app.network')),
  // the URLs the app opens: { url, opened }, whether another app or this one took it
  openedURLs: pattern => internal.openedURLs(pattern),
  waitForOpenedURL: (pattern, options) => internal.waitForOpenedURL(pattern, options),
  // the app's clock (clock.js)
  clock: Object.freeze(internal.trackAll(internal.clock, 'app.clock')),
  // what Playwright calls differently (playwright.js)
  ...internal.page,
  ...(internal.mouse && { mouse: Object.freeze(internal.trackAll(internal.mouse, 'app.mouse')) }),
}, 'app'), 'app'));
internal.page.app = app;

const objc = Object.freeze({
  // send(target, "selector:with:", ...args): target is an object from an earlier call, or a class name
  send: (...args) => {
    internal.stir();
    return native.objc.send(...args);
  },
  class: name => native.objc.cls(name),
  describe: object => native.objc.describe(object),
  methods: (className, filter) => native.objc.methods(className, filter),
  classes: filter => native.objc.classes(filter ?? ''),
});

const performance = Object.freeze({ now: () => native.clock.uptime() });

for (const [name, value] of Object.entries({ app, page: app, expect: internal.expect, objc, sleep: internal.trackedSleep, performance })) {
  Object.defineProperty(globalThis, name, { value, writable: false, enumerable: false, configurable: false });
}
