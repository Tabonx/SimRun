// springboard.js — what iOS shows over the app (docs/springboard.md): the `springboard` global, with the locators and the
// snapshot that `app` has. They run in SpringBoard's process, on the elements it has there; a touch goes to the screen,
// as all of them do.

const { waitForIdle } = internal;

const json = v => JSON.stringify(v ?? {});
const inSpringBoard = async source => JSON.parse(await new Promise((resolve, reject) => {
  native.system('springboard', { operation: 'eval', source }, (value, error) =>
    error === null ? resolve(value) : reject(new Error(error.replace(/^Error: /, '').replace(/\n +at .*/gs, ''))));
}));

const locators = {};
const touched = async (locator, action, options, hold) => {
  const find = () => inSpringBoard(`${locator._source}._one('${action}', ${json({ ...options, reach: true })}).then(e => e.tapPoint)`);
  await find();
  await waitForIdle();   // a banner that still comes or goes takes no touch
  const p = await find();
  await internal.tapAt(p.x, p.y, hold, { what: `${locator}.${action}()` });
  await waitForIdle();
};

class RemoteLocator {
  constructor(source) {
    this._source = source;
  }
  toString() {
    return this._source.replace(/^app/, 'springboard');
  }
  first() {
    return new RemoteLocator(`${this._source}.first()`);
  }
  last() {
    return new RemoteLocator(`${this._source}.last()`);
  }
  nth(i) {
    return new RemoteLocator(`${this._source}.nth(${Number(i)})`);
  }
  async tap(options) {
    await touched(this, 'tap', options);
  }
  async longPress({ duration = 800, ...options } = {}) {
    await touched(this, 'longPress', options, duration);
  }
}
for (const name of ['count', 'isVisible', 'isEnabled', 'info', 'text', 'value', 'waitFor', 'activate', 'action', 'scrollIntoView', 'fill', 'type', 'press']) {
  const typing = name === 'fill' || name === 'type', acts = typing || ['activate', 'action', 'press'].includes(name);
  RemoteLocator.prototype[name] = async function (...args) {
    if (typing && !(await this.info(args[1])).focused) {
      await this.tap(args[1]);
    }
    const value = await inSpringBoard(`${this._source}.${name}(${args.map(json).join(', ')})`);
    internal.sent(acts && `${this}.${name}(${typing || name === 'press' ? '…' : ''})`);
    return value;
  };
}
for (const [name, make] of Object.entries(internal.locators)) {
  // a locator says how it was made; a ref is SpringBoard's own
  locators[name] = (...args) => new RemoteLocator(`app.${name === 'ref' ? `ref(${json(args[0])})` : make(...args)}`);
  if (name !== 'ref') {
    RemoteLocator.prototype[name] = function (...args) {
      return new RemoteLocator(`${this._source}.${make(...args)}`);
    };
  }
}
internal.named(internal.trackAll(RemoteLocator.prototype, String), 'A locator of springboard');

const expectHere = internal.expect;
internal.expect = Object.assign(target => {
  if (!(target instanceof RemoteLocator)) {
    return expectHere(target);
  }
  const matchers = negated => new Proxy({}, {
    get: (_, name) => name === 'not' ? matchers('.not') : internal.trackAll({
      [name]: async (...args) => {
        await inSpringBoard(`expect(${target._source})${negated}.${name}(${args.map(a => a instanceof RegExp ? String(a) : JSON.stringify(a)).join(', ')})`);
      },
    }, `expect(${target})${negated}`)[name],
  });
  return matchers('');
}, expectHere);

const springboard = Object.freeze(internal.named(internal.trackAll({
  ...locators,
  snapshot: options => inSpringBoard(`app.snapshot(${json(options)})`),
  eval: source => inSpringBoard(String(source)),
}, 'springboard'), 'springboard'));

Object.defineProperty(globalThis, 'springboard', { value: springboard, writable: false, enumerable: false, configurable: false });
