// app.js — the globals scripts see: app, expect, objc and sleep (plus setTimeout, clearTimeout and console from
// context.m). They can't be reassigned, so a script can't break the next one by accident.

const { locators, waitForIdle, defaults } = internal;

const app = Object.freeze(internal.named(internal.trackAll({
  // finding elements (locator.js)
  getByRole: (role, options) => locators.getByRole(role, options),
  getByText: (text, options) => locators.getByText(text, options),
  getByLabel: (text, options) => locators.getByLabel(text, options),
  getByTestId: id => locators.getByTestId(id),
  ref: ref => locators.ref(ref),
  // the screen as text, with refs (snapshot.js); await it
  snapshot: options => internal.snapshot(options),

  // input at scene points, and keys; each resolves once the UI has settled, touches with `settle: false` when the finger is up
  tap: async (x, y, { settle = true } = {}) => {
    await internal.tapAt(x, y);
    await (settle && waitForIdle());
  },
  longPress: async (x, y, { duration = 800, settle = true } = {}) => {
    await internal.tapAt(x, y, duration);
    await (settle && waitForIdle());
  },
  swipe: async (x0, y0, x1, y1, { duration = 300, settle = true } = {}) => {
    await internal.swipe(x0, y0, x1, y1, duration);
    await (settle && waitForIdle());
  },
  // scrollTo(locator) or scrollTo('bottom'): down through a long screen, whose far rows don't exist yet
  scrollTo: async target => {
    const { width, height } = native.ui.screen(), locator = target instanceof internal.Locator && target.first();
    if (!locator && target !== 'bottom') {
      throw new TypeError("scrollTo takes a locator or 'bottom'; app.swipe goes the other ways");
    }
    for (let before, now, i = 0; i < 100; i++, before = now) {
      if (locator && await locator.count()) {
        return locator.scrollIntoView();
      }
      const moving = (await app.ax.elements()).filter(e => !e.groups.some(g => g.kind === 'tabBar'));   // which hides and comes back
      now = JSON.stringify(moving.map(e => [e.name, e.frame]));
      if (now === before) {
        break;
      }
      if (locator) {   // not so far that a row comes and goes meanwhile
        await internal.swipe(width / 2, height * 0.7, width / 2, height * 0.35, 200, 100);
      } else {
        await internal.swipe(width / 2, height * 0.75, width / 2, height * 0.25);
      }
      await waitForIdle();
    }
    if (locator) {
      throw new Error(`scrollTo: ${locator} isn't on the way down to the end of the screen`);
    }
  },
  crown: async (delta, { duration = 300 } = {}) => {
    await internal.crown(delta, duration);
    await waitForIdle();
  },
  type: async text => {
    await internal.type('type', text);
    await waitForIdle();
  },
  press: async key => {
    internal.press(key);
    await waitForIdle();
  },

  // what the Simulator's menus switch, e.g. set({ appearance: 'dark', 'text-size': 'accessibility3' }); 'default' undoes one
  set: async changes => {
    native.settings.set(changes);
    await waitForIdle();
  },
  settings: () => native.settings.get(),

  // waitForIdle({ quiet, timeout }): until no frame has been drawn for `quiet` ms (true), or `timeout` ms (false)
  waitForIdle: options => waitForIdle(options),
  // screenshot({ path }): the screen once it has settled, into a PNG; a relative path is relative to simrun's directory
  screenshot: async ({ path, ...rest } = {}) => {
    if (typeof path !== 'string' || Object.keys(rest).length) {
      throw new TypeError('screenshot takes { path: "screen.png" }: the whole screen as it is');
    }
    await waitForIdle();
    return new Promise((resolve, reject) => {
      native.screenshot(path, (saved, error) => error ? reject(new Error(`screenshot: ${error}`)) : resolve(saved));
    });
  },
  // the screen in points: { width, height, scale }
  screen: () => native.ui.screen(),
  // how long actions, waitFor and expect wait (ms; 5000 to start with)
  setDefaultTimeout: ms => {
    defaults.timeout = ms;
  },

  // what's underneath: the accessibility elements as records, the raw accessibility tree, the view hierarchy
  ax: Object.freeze(internal.trackAll({
    elements: async ({ all = false } = {}) => {
      await internal.ready();
      return (await internal.collect()).filter(e => all || e.visible);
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
  // the app's clock (clock.js)
  clock: Object.freeze(internal.trackAll(internal.clock, 'app.clock')),
  // what Playwright calls differently (playwright.js)
  ...internal.page,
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

for (const [name, value] of Object.entries({ app, page: app, expect: internal.expect, objc, sleep: internal.trackedSleep })) {
  Object.defineProperty(globalThis, name, { value, writable: false, enumerable: false, configurable: false });
}
