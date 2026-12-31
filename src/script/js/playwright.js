// playwright.js — Playwright's own names for what the API calls differently, as agents write them from memory.

const { Locator, locators, poll, defaults } = internal;
const page = internal.page = {};

const isOn = e => e.value === 'on' || e.selected;
const same = {
  click: 'tap', textContent: 'text', innerText: 'text', inputValue: 'value', pressSequentially: 'type',
  scrollIntoViewIfNeeded: 'scrollIntoView',
};
for (const [theirs, ours] of Object.entries(same)) {
  Object.defineProperty(Locator.prototype, theirs, { value: Locator.prototype[ours], writable: true });
}

const methods = {
  async clear(opts) {
    return this.fill('', opts);
  },
  async boundingBox(opts) {
    return (await this.info(opts)).frame;
  },
  async isHidden() {
    return !await this.isVisible();
  },
  async isDisabled(opts) {
    return (await this.info(opts)).disabled;
  },
  async isChecked(opts) {
    return isOn(await this.info(opts));
  },
  async setChecked(on, opts = {}) {
    if (await this.isChecked(opts) === on) {
      return;
    }
    await this.tap(opts);
    const { done } = await poll(async () => ({ done: await this.isChecked(opts) === on }), opts.timeout ?? defaults.timeout);
    if (!done) {
      throw new Error(`setChecked: tapped ${this}, but it is still ${on ? 'off' : 'on'}`);
    }
  },
  async check(opts) {
    return this.setChecked(true, opts);
  },
  async uncheck(opts) {
    return this.setChecked(false, opts);
  },
  async allTextContents() {
    return (await this._find()).found.map(internal.textOf);
  },
};
for (const [name, value] of Object.entries(methods)) {
  Object.defineProperty(Locator.prototype, name, { value, writable: true });
}

page.locator = selector => {
  const [, id] = /^#([\w.:-]+)$/.exec(selector) ?? [], [, text] = /^text=(.+)$/.exec(selector) ?? [];
  if (id) {
    return locators.getByTestId(id);
  }
  if (text) {
    return locators.getByText(text);
  }
  throw new Error(`locator: an app has no CSS, only "#identifier" and "text=…". Use getByRole, getByText or getByTestId, ` +
                  'on a web page too');
};
page.getByPlaceholder = (text, options) => locators.getByPlaceholder(text, options);
page.emulateMedia = async ({ colorScheme, ...rest } = {}) => {
  if (![null, 'light', 'dark'].includes(colorScheme) || Object.keys(rest).length) {
    throw new TypeError('emulateMedia takes { colorScheme: "light" }, "dark" or null for what it was. app.set has the rest');
  }
  await page.app.set({ appearance: colorScheme ?? 'default' });
};
page.waitForTimeout = ms => internal.sleep(ms);
page.goBack = async () => {
  const button = locators.getByTestId('BackButton').first();
  if (!await button.count()) {
    throw new Error('goBack: this screen has no back button. app.snapshot() shows what leads back');
  }
  await button.tap();
};
page.keyboard = Object.freeze({
  press: key => page.app.press(key),
  type: text => page.app.type(text),
});
