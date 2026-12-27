// web.js — the `web` global: the page in the app's front web view (a WKWebView, SFSafariViewController or a web
// sign-in). Elements are found by CSS selector, or by what they say: "text=Sign in".

const { poll, waitForIdle, defaults } = internal;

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

// Waits for the element, as actions on locators do, then runs `body` with it as `e`.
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
    throw problem ?? new Error(`web.${what}: timed out after ${r.waited} ms waiting for ${selector}`);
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
  // the page as text, each control with a selector for click and fill
  snapshot: () => run(`${helpers}
    const quote = s => JSON.stringify(s), lines = [];
    const selector = e => {
      const one = s => document.querySelectorAll(s).length === 1;
      if (e.id && one('#' + CSS.escape(e.id))) { return '#' + CSS.escape(e.id); }
      const named = e.tagName.toLowerCase() + '[name=' + quote(e.name || '') + ']';
      if (e.name && one(named)) { return named; }
      return name(e) ? 'text=' + name(e).slice(0, 60) : e.tagName.toLowerCase();
    };
    const walk = node => {
      if (node.nodeType === 3) {
        const text = node.textContent.trim().replace(/\\s+/g, ' ');
        if (text) { lines.push('- text ' + quote(text)); }
        return;
      }
      if (node.nodeType !== 1 || /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE)$/.test(node.tagName) || getComputedStyle(node).display === 'none') { return; }
      const tag = node.tagName, type = node.type;
      const role = tag === 'A' && node.href ? 'link' : tag === 'BUTTON' || /^(submit|button|reset|image)$/.test(type) || node.getAttribute('role') === 'button' ? 'button'
        : /^H[1-6]$/.test(tag) ? 'heading' : tag === 'SELECT' ? 'select' : /^(checkbox|radio)$/.test(type) ? type
        : (tag === 'INPUT' && type !== 'hidden') || tag === 'TEXTAREA' ? 'textbox' : null;
      if (role && visible(node)) {
        const value = /^(textbox|select)$/.test(role) ? ' value=' + quote(type === 'password' ? '•'.repeat(node.value.length) : node.value) : '';
        lines.push('- ' + role + (name(node) ? ' ' + quote(name(node)) : '') + value + (node.checked ? ' checked' : '') + (node.disabled ? ' disabled' : '') +
                   (role === 'heading' ? '' : ' [' + selector(node) + ']'));
      } else if (tag === 'LABEL' && node.control) {
        return node.contains(node.control) ? walk(node.control) : undefined;
      } else {
        (node.shadowRoot || node).childNodes.forEach(walk);
      }
    };
    if (document.body) { walk(document.body); }
    return '- page ' + quote(document.title) + ' ' + location.href + '\\n' + lines.join('\\n');`),
  text: (selector = 'body', options) => on('text', selector, 'return e.innerText', options),
  waitFor: async (selector, options) => {
    await on('waitFor', selector, 'return true', options);
  },
  // taps it, scrolled into view first, with a real touch
  click: async (selector, options) => {
    const timeout = options?.timeout ?? defaults.timeout;
    const { done, value: p, waited } = await poll(async () => {
      const { x, y } = await on('click', selector, `
        e.scrollIntoView({ behavior: 'instant', block: 'center', inline: 'nearest' });
        const r = e.getBoundingClientRect();
        return { x: r.x + r.width / 2 + scrollX, y: r.y + r.height / 2 + scrollY };`, options);
      const value = await new Promise(resolve => native.web.point(x, y, resolve));
      return { done: !!value?.reaches, value };
    }, timeout);
    if (!done) {
      throw new Error(`web.click: timed out after ${waited} ms: a touch on ${selector} doesn't reach the page`);
    }
    await internal.tapAt(p.x, p.y);
    await waitForIdle();
  },
  // replaces a field's text, as if typed at once: the page gets its input and change events
  fill: async (selector, text, options) => {
    await on('fill', selector, `
      if (e.tagName === 'SELECT') {   // by its option; the focus would open its menu
        const option = [...e.options].find(o => o.value === text || o.label.trim() === text);
        if (!option) { throw new Error(selector + ' has no option ' + JSON.stringify(text)); }
        text = option.value;
      } else { e.focus(); }
      if (e.isContentEditable) { e.textContent = text; } else {
        const proto = e.tagName === 'TEXTAREA' ? HTMLTextAreaElement : e.tagName === 'SELECT' ? HTMLSelectElement : HTMLInputElement;
        Object.getOwnPropertyDescriptor(proto.prototype, 'value').set.call(e, text);
      }
      e.dispatchEvent(new InputEvent('input', { bubbles: true, data: text, inputType: 'insertText' }));
      e.dispatchEvent(new Event('change', { bubbles: true }));
      return true;`, { ...options, text: String(text) });
    await waitForIdle();
  },
}, 'web'), 'web'));

Object.defineProperty(globalThis, 'web', { value: web, writable: false, enumerable: false, configurable: false });
