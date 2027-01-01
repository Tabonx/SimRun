// clock.js — app.clock: the app's time, after Playwright's page.clock. Only an app launched with a clock of its own
// (`skyroom run --date`, `--clock`) has one to set.

const own = f => (...args) => {
  if (!native.clock.own) {
    native.clock.missing?.();
    throw new Error('This app runs on the Mac\'s clock. Launch it with `skyroom run --clock manual`, `--clock <speed>` or `--date <date>`');
  }
  return f(...args);
};

// A date: a Date, ms since 1970, or a string new Date() takes.
const dateOf = d => {
  const ms = d instanceof Date ? d.getTime() : typeof d === 'number' ? d : new Date(d).getTime();
  if (!Number.isFinite(ms)) {
    throw new Error(`Not a date: ${d}`);
  }
  return ms;
};
// A span: ms, or "mm:ss" or "hh:mm:ss".
const spanOf = t => {
  if (typeof t === 'number' && t >= 0) {
    return t;
  }
  if (!/^\d+(:\d\d){1,2}$/.test(t)) {
    throw new Error(`Not a time span: ${t} (ms, "mm:ss" or "hh:mm:ss")`);
  }
  return t.split(':').reduce((s, part) => s * 60 + +part, 0) * 1000;
};

const setRate = rate => {
  native.clock.setRate(rate);
  native.ui.drawHeld();
};

internal.clock = {
  now: own(() => new Date(native.clock.now())),
  // 0: manual
  rate: own(() => native.clock.rate()),
  runFor: own(span => internal.sleep(spanOf(span))),
  fastForward: own(async span => {
    native.clock.jump(spanOf(span));
    await internal.waitForIdle();
  }),
  setFixedTime: own(async date => {
    native.clock.setDate(dateOf(date), true);
    await internal.waitForIdle();
  }),
  setSystemTime: own(async date => {
    native.clock.setDate(dateOf(date), false);
    await internal.waitForIdle();
  }),
  pause: own(() => setRate(0)),
  resume: own((rate = 1) => {
    if (!(rate > 0)) {
      throw new Error(`Not a speed: ${rate}`);
    }
    setRate(rate);
  }),
  timers: own((within = 60000) => native.clock.timers(spanOf(within)).map(t => ({ ...t, in: t.in * 1000 }))),
};
