// expect.js — assertions, as in Playwright. On a locator they retry until they hold or the timeout passes:
//   await expect(app.getByText("Saved")).toBeVisible()
//   await expect(app.getByRole("textbox")).toHaveValue("hello", { timeout: 10000 })
//   await expect(app.getByRole("button", { name: "Delete" })).not.toBeVisible()
// On any other value they check once: expect(n).toBe(3), or until they hold with a function that gives it:
//   await expect.poll(() => app.getByRole("row").count()).toBeGreaterThan(3)
// A failed assertion throws, so `skyroom eval` exits 1.

const { poll, defaults, textOf, Locator } = internal;

const normalize = s => String(s).replace(/\s+/g, ' ').trim();
const textMatches = (actual, expected, substring) => {
  if (expected instanceof RegExp) {
    return new RegExp(expected).test(normalize(actual));
  }
  return substring ? normalize(actual).includes(normalize(expected)) : normalize(actual) === normalize(expected);
};
const show = v => v instanceof RegExp ? String(v) : JSON.stringify(v);

// Each locator matcher: what it expects (for the message), and a check of the matching elements returning
// { pass, received } (received: what was there instead, for the message). `unsure`: neither it nor its opposite holds.
const one = (found, f) => found.length === 1 ? f(found[0]) : { unsure: true, received: found.length ? `${found.length} elements` : 'no element' };
const locatorMatchers = {
  toBeVisible: () => ({ expected: 'visible', check: found => found.length ? one(found, e => ({ pass: e.visible, received: internal.describe(e) })) : { pass: false, received: 'no element' } }),
  toBeHidden: () => ({ expected: 'hidden', check: found => ({ pass: !found.some(e => e.visible), received: 'visible' }) }),
  toBeEnabled: () => ({ expected: 'enabled', check: found => one(found, e => ({ pass: !e.disabled, received: 'disabled' })) }),
  toBeDisabled: () => ({ expected: 'disabled', check: found => one(found, e => ({ pass: e.disabled, received: 'enabled' })) }),
  toBeSelected: () => ({ expected: 'selected', check: found => one(found, e => ({ pass: e.selected, received: 'not selected' })) }),
  toBeFocused: () => ({ expected: 'focused', check: found => one(found, e => ({ pass: e.focused, received: 'not focused' })) }),
  toHaveText: t => ({ expected: `text ${show(t)}`, check: found => one(found, e => ({ pass: textMatches(textOf(e), t), received: show(textOf(e)) })) }),
  toContainText: t => ({ expected: `text containing ${show(t)}`, check: found => one(found, e => ({ pass: textMatches(textOf(e), t, true), received: show(textOf(e)) })) }),
  toHaveValue: v => ({ expected: `value ${show(v)}`, check: found => one(found, e => ({ pass: textMatches(e.value, v), received: show(e.value) })) }),
  toBeChecked: () => ({ expected: 'on', check: found => one(found, e => ({ pass: e.value === 'on' || e.selected, received: 'off' })) }),
  toBeAttached: () => ({ expected: 'an element', check: found => ({ pass: found.length > 0, received: 'no element' }) }),
  toHaveCount: n => ({ expected: `${show(n)} elements`, check: found => ({ pass: found.length === n, received: `${found.length}` }) }),
};

const expectLocator = (locator, negated) => {
  const m = {};
  for (const [name, make] of Object.entries(locatorMatchers)) {
    m[name] = async (...args) => {
      // the last argument may be { timeout }
      const opts = args.length > make.length && typeof args[args.length - 1] === 'object' ? args.pop() : {};
      const timeout = opts.timeout ?? defaults.timeout;
      const { expected, check } = make(...args);
      let last, elements, found;
      const r = await poll(async () => {
        ({ elements, found } = await locator._find());
        last = check(found);
        return { done: !last.unsure && last.pass !== negated };
      }, timeout);
      if (r.done) {
        return;
      }
      const received = found.length ? (negated && !last.unsure ? expected : last.received) + (found.length > 1 ? `:${internal.lines(found, 4)}` : '')
        : locator._absent(elements);
      throw new Error(`expect(${locator})${negated ? '.not' : ''}.${name}(${args.map(show).join(', ')}) failed after ${timeout} ms\n` +
                      `  expected: ${negated ? 'not ' : ''}${expected}\n  received: ${received}`);
    };
  }
  return m;
};

const sameValue = (a, b) => {
  if (a === b || Object.is(a, b)) {
    return true;
  }
  if (!a || !b || typeof a !== 'object' || typeof b !== 'object' || Array.isArray(a) !== Array.isArray(b)) {
    return false;
  }
  if (a instanceof Date || b instanceof Date) {
    return a instanceof Date && b instanceof Date && sameValue(a.getTime(), b.getTime());
  }
  return a.length === b.length && Object.keys({ ...a, ...b }).every(key => sameValue(a[key], b[key]));
};
const valueMatchers = {
  toBe: (v, x) => [Object.is(v, x), show(x)],
  toEqual: (v, x) => [sameValue(v, x), show(x)],
  toContain: (v, x) => [v != null && v.includes(x), `something containing ${show(x)}`],
  toMatch: (v, re) => [typeof v === 'string' && new RegExp(re).test(v), `a string matching ${String(re)}`],
  toBeTruthy: v => [!!v, 'truthy'],
  toBeFalsy: v => [!v, 'falsy'],
  toBeGreaterThan: (v, x) => [v > x, `more than ${x}`],
  toBeGreaterThanOrEqual: (v, x) => [v >= x, `at least ${x}`],
  toBeLessThan: (v, x) => [v < x, `less than ${x}`],
  toBeLessThanOrEqual: (v, x) => [v <= x, `at most ${x}`],
  toBeCloseTo: (v, x, digits = 2) => [Math.abs(v - x) < 10 ** -digits / 2, `close to ${x}`],
  toHaveLength: (v, n) => [v?.length === n, `a length of ${n}`],
  toBeNull: v => [v === null, 'null'],
  toBeUndefined: v => [v === undefined, 'undefined'],
  toBeDefined: v => [v !== undefined, 'defined'],
};
// Throws if the matcher doesn't hold for the value. `after`: how long that was tried for, if more than once
const checkValue = (what, value, negated, name, args, after = '') => {
  const [pass, expected] = valueMatchers[name](value, ...args);
  if (pass === negated) {
    throw new Error(`${what}${negated ? '.not' : ''}.${name}() failed${after}\n  expected: ${negated ? 'not ' : ''}${expected}\n  received: ${internal.formatValue(value)}`);
  }
};
const forValue = make => Object.fromEntries(Object.keys(valueMatchers).map(name => [name, make(name)]));
const expectValue = (value, negated) => forValue(name => (...args) => checkValue('expect(…)', value, negated, name, args));

// An error of f itself ends it, as in Playwright
const expectPolled = (f, negated, { timeout = defaults.timeout, intervals = [60], message }) => forValue(name => async (...args) => {
  let failure;
  await poll(async () => {
    const value = await f();
    try {
      checkValue('expect.poll(…)', value, negated, name, args, ` after ${timeout} ms`);
      failure = undefined;
    } catch (e) {
      failure = e;
    }
    return { done: !failure };
  }, timeout, intervals, 1);
  if (failure) {
    failure.message = message ? `${message}\n${failure.message}` : failure.message;
    throw failure;
  }
});
internal.expectPoll = (f, options = {}) => {
  const { timeout, intervals, message, ...rest } = typeof options === 'string' ? { message: options } : options;
  if (typeof f !== 'function' || Object.keys(rest).length || (intervals && !(intervals.length && intervals.every(ms => ms > 0)))) {
    throw new TypeError('expect.poll takes a function, and { timeout: 5000, intervals: [100, 250], message: "…" }');
  }
  const m = expectPolled(f, false, { timeout, intervals, message });
  m.not = expectPolled(f, true, { timeout, intervals, message });
  return m;
};

internal.expect = target => {
  const make = target instanceof Locator ? expectLocator : expectValue;
  const m = make(target, false);
  m.not = make(target, true);
  return m;
};
