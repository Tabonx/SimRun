// web.js — the `web` global: the page in the app's front web view (a WKWebView, SFSafariViewController or a web
// sign-in). Reads it and runs JavaScript in it; the locators of `app` tap and fill what
// is on it. Elements are found by CSS selector, or by what they say: "text=Sign in".

const { poll, defaults } = internal;

const run = (source, args = {}) => new Promise((resolve, reject) => {
  native.web.run(source, args, (value, error) =>
    error === null ? resolve(value) : reject(new Error(error === 'no web view' ? 'web: no web view is on the screen' : `web: ${error}`)));
});

// In the page: `find` for the others, before their own code.
const helpers = `
  const visible = e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && getComputedStyle(e).visibility !== 'hidden'; };
  const name = e => (e.getAttribute('aria-label') || (e.labels && e.labels[0] && e.labels[0].innerText) || e.placeholder ||
                     (/^(submit|button|reset)$/.test(e.type) && e.value) || e.innerText || e.alt || e.title || '').trim().replace(/\\s+/g, ' ');
  const all = selector => {
    const roots = [document];
    for (const root of roots) { root.querySelectorAll('*').forEach(e => { if (e.shadowRoot) { roots.push(e.shadowRoot); } }); }
    return roots.flatMap(root => [...root.querySelectorAll(selector)]).filter(visible);
  };
  const find = selector => {
    if (!selector.startsWith('text=')) { return all(selector)[0]; }
    const text = selector.slice(5).trim().toLowerCase();
    const named = all('a,button,input,select,textarea,label,[role],[onclick],h1,h2,h3,h4,h5,h6,p,li,td,span,div');
    const exact = named.filter(e => name(e).toLowerCase() === text);
    const found = exact.find(e => !exact.some(o => o !== e && e.contains(o))) || named.filter(e => name(e).toLowerCase().includes(text)).pop();
    return found && found.tagName === 'LABEL' && found.control || found;
  };`;

// Waits for the element, then runs `body` with it as `e`.
const on = async (what, selector, body, { timeout = defaults.timeout, ...args } = {}) => {
  let problem;
  const r = await poll(async () => {
    try {
      const value = await run(`${helpers} const e = find(selector); if (!e) { return null; } ${body}`, { selector, ...args });
      return { done: value !== null, value };
    } catch (e) {   // no web view yet, or the page is being replaced
      problem = e;
      return { done: false };
    }
  }, timeout);
  if (!r.done) {
    throw problem ?? new Error(`web.${what}: timed out after ${timeout} ms waiting for ${selector}`);
  }
  return r.value;
};

const web = Object.freeze(internal.named(internal.trackAll({
  // evaluate(source or function, ...arguments): runs in the page, which may return a promise
  evaluate: (code, ...args) => typeof code === 'function'
    ? run(`return await (${code})(...args)`, { args })
    : run(`return await (0, eval)(code)`, { code: String(code) }),
  url: () => run('return location.href'),
  title: () => run('return document.title'),
  text: (selector = 'body', options) => on('text', selector, 'return e.innerText', options),
  waitFor: async (selector, options) => {
    await on('waitFor', selector, 'return true', options);
  },
}, 'web'), 'web', { snapshot: 'app.snapshot()', click: 'app.getByRole("button", { name: "Sign in" }).tap()',
                          fill: 'app.getByRole("textbox", { name: "Email" }).fill("me@example.com")' }));

Object.defineProperty(globalThis, 'web', { value: web, writable: false, enumerable: false, configurable: false });
