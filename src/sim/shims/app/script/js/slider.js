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

// The thumb of a UISlider under a finger. It doesn't go exactly where the finger goes, nor is it known which value is
// where, so each move is made from what the last ones did. A thumb that still slides to its step would be caught on its
// way, and one in a list lets go of a finger that starts with a leap (iOS 26).
const drag = async (look, slider, deadline) => {
  await internal.waitForIdle();
  const { from, to, at: start } = slider(), length = Math.hypot(to.x - from.x, to.y - from.y);
  let at = start, way = at, { left } = await look(), slope;   // slope: how much the value changes from end to end
  let part = 1;   // of the way that is left: half as much each time it was too much, as "80 %" is rounded
  let lost = false;   // the finger is as far as it goes, the thumb isn't
  const touch = (phase, way, off = 0) => native.ui.touch(0, phase, from.x + (to.x - from.x) * way + off, from.y + (to.y - from.y) * way);
  const spare = 60 / length;   // the thumb stays behind the finger by the way that made it a drag
  const first = at <= 0 ? 0.1 : at >= 1 ? -0.1 : Math.sign(left) * 0.1;
  touch(1, way);
  try {
    for (let moves = 0; left && moves < 20 && native.clock.uptime() < deadline; moves++) {
      const ahead = slope ? left / slope * part : first, last = way;
      if (ahead > 0 ? at >= 1 : at <= 0) {
        break;
      }
      way = Math.min(Math.max(way + Math.min(Math.max(at + ahead, 0), 1) - at, -spare), 1 + spare);
      lost = way === last;
      if (lost) {
        break;
      }
      const steps = moves ? 1 : 10;
      for (let i = 1; i <= steps; i++) {
        touch(2, last + (way - last) * i / steps);
        await internal.sleep(i < steps ? 16 : 50);
      }
      const before = { at, left };
      ({ at } = slider());
      ({ left } = await look());
      if (Math.abs(at - before.at) > 0.02 && left !== before.left) {
        slope = (before.left - left) / (at - before.at);
      }
      part /= left * before.left < 0 ? 2 : 1;
    }
    for (let i = 1; i <= 12; i++) {   // UIKit lets it fly on after a finger that moved a lot in its last touches
      touch(2, way, i % 2 ? 0.01 : 0);
      await internal.sleep(16);
    }
  } finally {
    touch(3, way);
  }
  // a point of the finger more or less
  return { near: Math.abs(slope) / length || 0, lost };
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
  return { near: 0 };
};

internal.adjust = async (locator, element, wanted, timeout) => {
  if (element.groups.some(g => g.kind === 'webView')) {
    throw new Error(`fill: ${locator} is in a web page: web.fill(selector, ${internal.formatJSON(wanted)}) sets it`);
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
  const { ref, left, value } = await look(), slider = () => native.ax.slider(ref);
  if (!wanted.trim() || (slider() && Number.isNaN(localized(wanted)) && !Number.isNaN(localized(value)) && left !== 0)) {
    fail(`can't be ${internal.formatJSON(wanted)}. ${values()}`);
  }
  const { near, lost } = left === 0 ? { near: 0 } : left && slider() ? await drag(look, slider, deadline) : await step(look, deadline);
  const { done } = await internal.poll(async () => ({ done: Math.abs((await look()).left) <= near }), 500);
  if (done) {
    return;
  }
  if (lost) {
    fail('doesn\'t follow a finger on its thumb');
  }
  if (native.clock.uptime() > deadline) {
    fail(`isn't ${internal.formatJSON(wanted)} after ${timeout} ms. ${values()}`);
  }
  const compared = [...seen].map(value => ({ value, left: distance(wanted, value) })).filter(v => v.left).sort((a, b) => Math.abs(a.left) - Math.abs(b.left));
  const nearest = [compared.find(v => v.left > 0), compared.find(v => v.left < 0)].filter(Boolean).map(v => v.value);
  fail(`can't be ${internal.formatJSON(wanted)}. ${nearest.length ? `The nearest it takes: ${nearest.join(' and ')}` : values()}`);
};
