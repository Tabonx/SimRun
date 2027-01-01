// slider.js — fill("9") on what is adjustable: a slider, a rating, a picker wheel. The value is meant as a snapshot shows
// it, "9 of 10" or "70 %": what an app's own range is can't be told (inside, SwiftUI's sliders go from 0 to 1).

// Each space, apostrophe and minus in one spelling, for an app, a snapshot and a script write them differently.
const plain = text => text.replace(/\s/g, ' ').replaceAll('’', "'").replaceAll('−', '-');
const digits = /-?[.,]?\d+(?:[.,' ]\d+)*/;
// "1 250,5" as the app's region writes it, NaN if the digits aren't one number: "5'10", "1.2.3". JavaScriptCore's own is
// always en-US.
const localized = text => {
  const group = plain(native.objc.send(native.objc.send('NSLocale', 'currentLocale'), 'groupingSeparator'));
  const [number] = digits.exec(plain(text)) ?? ['none'];
  return Number(number.replaceAll(new RegExp(`[${group}](?=\\d{3}(?!\\d))`, 'g'), '').replace(',', '.'));
};
const same = (a, b) => a.replaceAll(' ', '').toLowerCase() === b.replaceAll(' ', '').toLowerCase();

// How much is left from `value` to `wanted`: 0 once it is there, NaN if they can't be compared.
const distance = (...texts) => {
  const [wanted, value] = texts.map(plain);
  if (same(wanted, value)) {
    return 0;
  }
  const isNumber = /^ *%? *$/.test(wanted.replace(digits, ''));
  const left = localized(wanted) - localized(value);
  return left || (isNumber ? left : NaN);
};

// A UISlider, set to where its value should be. Which value is where isn't known: each try goes as far as the last one says
// is left, until there is one on each side of the value, then between the two. A slider with steps goes to the nearest by itself.
const slide = async (look, deadline) => {
  let { ref, left } = await look(), at = native.ax.slider(ref), by = at < 0.5 ? 0.1 : -0.1, halve = false;
  const sides = { [left > 0]: { at, left } };
  while (left && native.clock.uptime() < deadline) {
    const { true: a, false: b } = sides, between = a && b, before = { at, left };
    halve = between && !halve;   // the shown value is rounded, so its proportion alone may never get there
    const to = between ? a.at + (b.at - a.at) * (halve ? 0.5 : a.left / (a.left - b.left)) : Math.min(Math.max(at + by, 0), 1);
    if (between ? Math.abs(a.at - b.at) < 1e-6 : to === at) {
      break;
    }
    native.ax.slide(ref, to);
    await internal.sleep(50);   // SwiftUI shows the value a frame later
    ({ ref, left } = await look());
    at = native.ax.slider(ref) ?? to;
    if (halve && (at === a.at || at === b.at)) {   // no step between them
      break;
    }
    sides[left > 0] = { at, left };
    by = left === before.left || at === before.at ? by * 2 : (at - before.at) * left / (before.left - left);
  }
};

// VoiceOver's swipes up and down, until the value is there, was passed, or comes again (a wheel that goes around).
const step = async (look, deadline) => {
  let now = await look();
  for (const up of Number.isNaN(now.left) ? [true, false] : [now.left > 0]) {
    const start = now.value;
    let was;
    do {
      was = now.value;
      native.ax.adjust(now.ref, up);
      // a wheel has no value while it turns
      await internal.poll(async () => ({ done: ![was, ''].includes((now = await look()).value) }), 500, 16);
    } while (now.value !== was && now.value !== start && (Number.isNaN(now.left) || (now.left && now.left > 0 === up)) && native.clock.uptime() < deadline);
    if (now.left === 0) {
      break;
    }
  }
};

internal.adjust = async (locator, element, wanted, timeout) => {
  if (internal.isOnPage(element)) {
    throw new Error(`fill: ${locator} is in a web page: set its value with web.evaluate() and send its input event`);
  }
  internal.stir();
  const seen = new Set(), deadline = native.clock.uptime() + timeout;
  const look = async () => {   // by its ref: the locator may have found it by the value it had
    const { ref } = element, { elements, found } = await locator._find();
    element = internal.withParts(elements).find(e => e.ref === ref) ?? found[0] ?? element;
    seen.add(element.value);
    return { ref: element.ref, value: element.value, left: distance(wanted, element.value) };
  };
  const fail = why => {
    throw new Error(`fill: ${internal.describe(element)} ${why}`);
  };
  const values = () => `It takes values such as ${[...seen].filter(Boolean).slice(0, 20).join(', ')}`;
  const { ref, left, value } = await look(), slides = native.ax.slider(ref) !== undefined;
  if (!wanted.trim() || (slides && Number.isNaN(localized(wanted)) && !Number.isNaN(localized(value)) && left !== 0)) {
    fail(`can't be ${internal.formatJSON(wanted)}. ${values()}`);
  }
  if (left !== 0) {
    internal.sent(`${locator}.fill(…)`);
    await (left && slides ? slide : step)(look, deadline);
  }
  if ((await internal.poll(async () => ({ done: (await look()).left === 0 }), 500)).done) {
    return;
  }
  if (native.clock.uptime() > deadline) {
    fail(`isn't ${internal.formatJSON(wanted)} after ${timeout} ms. ${values()}`);
  }
  const compared = [...seen].map(value => ({ value, left: distance(wanted, value) })).filter(v => v.left).sort((a, b) => Math.abs(a.left) - Math.abs(b.left));
  const nearest = [compared.find(v => v.left > 0), compared.find(v => v.left < 0)].filter(Boolean).map(v => v.value);
  fail(`can't be ${internal.formatJSON(wanted)}. ${nearest.length ? `The nearest it takes: ${nearest.join(' and ')}` : values()}`);
};
