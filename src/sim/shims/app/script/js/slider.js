// slider.js — fill("9") on what is adjustable: a slider, a rating, a picker wheel. The value is meant as a snapshot shows
// it, "9 of 10" or "70 %": what an app's own range is can't be told (inside, SwiftUI's sliders go from 0 to 1).

// "1 250,5" as the app's region writes it. JavaScriptCore's own is always en-US.
const localized = text => {
  const group = native.objc.send(native.objc.send('NSLocale', 'currentLocale'), 'groupingSeparator');
  const [digits = ''] = /[-−]?\d[\d.,\s]*/.exec(text) ?? [];
  return parseFloat(digits.replace('−', '-').replaceAll(new RegExp(`[${group}](?=\\d{3}(?!\\d))`, 'g'), '').replace(',', '.'));
};
const same = (a, b) => a.replaceAll(/\s/g, '').toLowerCase() === b.replaceAll(/\s/g, '').toLowerCase();

// How much is left from `value` to `wanted`: 0 once it is there, NaN if they can't be compared.
const distance = (wanted, value) => {
  if (same(wanted, value)) {
    return 0;
  }
  const isNumber = /^\s*[-−]?[\d.,\s]+%?\s*$/.test(wanted);
  const left = (isNumber && Number(wanted) || localized(wanted)) - localized(value);
  return left || (isNumber ? left : NaN);
};

// The thumb of a UISlider under a finger. It doesn't go exactly where the finger goes, nor is it known which value is
// where, so each move is made from what the last ones did. A thumb
// that still slides to its step would be caught on its way.
const drag = async (look, slider) => {
  await internal.waitForIdle();
  const { from, to } = slider();
  let { at } = slider(), way = at, { left } = await look(), slope;   // slope: how much the value changes from end to end
  const touch = (phase, off = 0) => native.ui.touch(0, phase, from.x + (to.x - from.x) * way + off, from.y + (to.y - from.y) * way);
  touch(1);
  try {
    for (let moves = 0; left && moves < 20 && (left > 0 ? at < 1 : at > 0); moves++) {
      const goal = slope ? Math.min(Math.max(at + left / slope, 0), 1) : at + Math.sign(left) * 0.1;
      way += goal - at;
      touch(2);
      await internal.sleep(50);
      const before = { at, left };
      ({ at } = slider());
      ({ left } = await look());
      if (Math.abs(at - before.at) > 0.02 && left !== before.left) {
        slope = (before.left - left) / (at - before.at);
      }
    }
    for (let i = 1; i <= 12; i++) {   // UIKit lets it fly on after a finger that moved a lot in its last touches
      touch(2, i % 2 ? 0.01 : 0);
      await internal.sleep(16);
    }
  } finally {
    touch(3);
  }
  // a point of the finger more or less
  return Math.abs(slope) / Math.hypot(to.x - from.x, to.y - from.y) || 0;
};

// VoiceOver's swipes up and down, until the value is there, was passed, or comes again (a wheel that goes around).
const step = async look => {
  let now = await look();
  for (const up of Number.isNaN(now.left) ? [true, false] : [now.left > 0]) {
    const start = now.value;
    let was;
    do {
      was = now.value;
      native.ax.adjust(now.ref, up);
      // a wheel has no value while it turns
      await internal.poll(async () => ({ done: ![was, ''].includes((now = await look()).value) }), 500, 16);
    } while (now.value !== was && now.value !== start && (Number.isNaN(now.left) || (now.left && now.left > 0 === up)));
    if (now.left === 0) {
      break;
    }
  }
  return 0;
};

internal.adjust = async (locator, { groups }, wanted) => {
  if (groups.some(g => g.kind === 'webView')) {
    throw new Error(`fill: ${locator} is in a web page: web.fill(selector, ${internal.formatJSON(wanted)}) sets it`);
  }
  internal.stir();
  const seen = new Set();
  let element;
  const look = async () => {
    element = (await locator._find()).found[0] ?? element;
    seen.add(element.value);
    return { ref: element.ref, value: element.value, left: distance(wanted, element.value) };
  };
  const { ref, left } = await look(), slider = () => native.ax.slider(ref);
  const near = left === 0 ? 0 : left && slider() ? await drag(look, slider) : await step(look);
  const { done } = await internal.poll(async () => ({ done: Math.abs((await look()).left) <= near }), 500);
  if (!done) {
    const values = [...seen].map(value => ({ value, left: distance(wanted, value) })).sort((a, b) => Math.abs(a.left) - Math.abs(b.left));
    const nearest = [values.find(v => v.left > 0), values.find(v => v.left < 0)].filter(Boolean).map(v => v.value);
    throw new Error(`fill: ${internal.describe(element)} can't be ${internal.formatJSON(wanted)}. ` +
                    (nearest.length ? `The nearest it takes: ${nearest.join(' and ')}` : `It takes values such as ${[...seen].filter(Boolean).slice(0, 20).join(', ')}`));
  }
};
