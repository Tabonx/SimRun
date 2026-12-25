// webpage.js — what is on a web page. Its accessibility tree is in WebKit's own process, out of an app's reach, so
// axweb.m runs this function in the page instead (in a JavaScript world of its own: the page can't see it).
//
// Returns the elements a screen reader would stop at, as JSON: { n, role, name, value, id, states, x, y, width, height },
// in the page's points. n names the DOM node for as long as it exists. With `activate`, clicks the element with that n.
const read = activate => {
  const nodes = globalThis.simrunNodes ??= { number: new WeakMap(), byNumber: new Map(), last: 0 };
  if (activate !== undefined) {
    const e = nodes.byNumber.get(activate)?.deref();
    e?.focus?.();
    e?.click?.();
    return JSON.stringify(!!e?.isConnected);
  }
  nodes.byNumber.clear();
  const out = [];
  const tidy = s => (s ?? '').replace(/\s+/g, ' ').trim();
  const roles = { A: e => e.hasAttribute('href') && 'link', BUTTON: 'button', SUMMARY: 'button', SELECT: 'button', TEXTAREA: 'textbox',
                  H1: 'heading', H2: 'heading', H3: 'heading', H4: 'heading', H5: 'heading', H6: 'heading',
                  IMG: e => e.alt !== '' && 'image', VIDEO: 'element', AUDIO: 'element',
                  INPUT: e => ({ button: 'button', submit: 'button', reset: 'button', image: 'button', file: 'button', color: 'button',
                                 checkbox: 'switch', radio: 'switch', range: 'slider', search: 'searchbox', hidden: null })[e.type] ??
                                (e.type === 'hidden' ? null : 'textbox') };
  const aria = { button: 'button', link: 'link', heading: 'heading', img: 'image', image: 'image', textbox: 'textbox', searchbox: 'searchbox',
                 switch: 'switch', checkbox: 'switch', radio: 'switch', menuitemcheckbox: 'switch', slider: 'slider', spinbutton: 'textbox',
                 combobox: 'button', tab: 'button', menuitem: 'button', option: 'button' };
  const roleOf = e => {
    const explicit = aria[e.getAttribute('role')];
    if (explicit) {
      return /^(INPUT|TEXTAREA)$/.test(e.tagName) && explicit === 'button' ? 'textbox' : explicit;
    }
    if (e.isContentEditable && !e.parentElement?.isContentEditable) {
      return 'textbox';
    }
    const r = roles[e.tagName];
    return typeof r === 'function' ? r(e) : r;
  };
  const nameOf = (e, role) => {
    const by = (e.getAttribute('aria-labelledby') ?? '').split(/\s+/).map(id => id && e.getRootNode().getElementById?.(id)?.textContent);
    const field = role === 'textbox' || role === 'searchbox';
    return tidy(by.join(' ')) || tidy(e.getAttribute('aria-label')) || tidy(e.alt) || tidy([...(e.labels ?? [])].map(l => l.innerText).join(' ')) ||
           (e.tagName === 'INPUT' && role === 'button' ? tidy(e.value) || tidy(e.type) : '') ||
           (field || e.tagName === 'SELECT' ? tidy(e.placeholder) : tidy(e.innerText) || tidy(e.querySelector?.('[alt]')?.alt)) || tidy(e.title);
  };
  const valueOf = (e, role) => {
    if (role === 'switch') {
      return (e.checked ?? (e.getAttribute('aria-checked') === 'true')) ? '1' : '0';
    }
    if (e.tagName === 'SELECT') {
      return tidy(e.selectedOptions[0]?.label);
    }
    if (role === 'textbox' || role === 'searchbox') {
      return e.type === 'password' ? '•'.repeat(e.value.length) : e.value ?? e.innerText;
    }
    return role === 'slider' ? String(e.value ?? e.getAttribute('aria-valuenow') ?? '') : '';
  };
  const add = (node, role, rect, at, more) => {
    if (rect.width < 1 || rect.height < 1 || out.length >= 3000) {
      return;
    }
    let n = nodes.number.get(node);
    if (!n) {
      nodes.number.set(node, n = ++nodes.last);
    }
    nodes.byNumber.set(n, new WeakRef(node));
    out.push({ n, role, x: rect.x + at.x, y: rect.y + at.y, width: rect.width, height: rect.height, ...more });
  };
  const visit = (e, at) => {
    if (e.nodeType === Node.TEXT_NODE) {
      const name = tidy(e.data);
      if (name) {
        const range = e.ownerDocument.createRange();
        range.selectNodeContents(e);
        add(e, 'text', range.getBoundingClientRect(), at, { name });
      }
      return;
    }
    if (e.nodeType !== Node.ELEMENT_NODE || e.getAttribute('aria-hidden') === 'true' || e.inert || /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|HEAD)$/.test(e.tagName)) {
      return;
    }
    const style = e.ownerDocument.defaultView.getComputedStyle(e);
    if (style.display === 'none') {
      return;
    }
    if (style.visibility === 'visible') {
      const role = roleOf(e);
      if (role && !(role === 'heading' && e.querySelector('a[href], button, input'))) {
        const pressed = e.getAttribute('aria-selected') ?? e.getAttribute('aria-pressed') ?? e.getAttribute('aria-current');
        add(e, role, e.getBoundingClientRect(), at, { name: nameOf(e, role), value: valueOf(e, role), id: e.id,
          selected: !!pressed && pressed !== 'false', disabled: e.disabled === true || e.getAttribute('aria-disabled') === 'true',
          focused: e.ownerDocument.hasFocus() && e.getRootNode().activeElement === e });
        return;
      }
      if (e.tagName === 'IFRAME' || e.tagName === 'FRAME') {
        const inside = e.contentDocument?.body, r = e.getBoundingClientRect();   // null for another site's page
        if (inside) {
          visit(inside, { x: at.x + r.x + e.clientLeft, y: at.y + r.y + e.clientTop });
        }
        return;
      }
    }
    if (e.tagName === 'SLOT' && e.assignedNodes().length) {
      e.assignedNodes().forEach(k => visit(k, at));
    } else {
      (e.shadowRoot ?? e).childNodes.forEach(k => visit(k, at));
    }
  };
  if (document.body) {
    visit(document.body, { x: scrollX, y: scrollY });
  }
  return JSON.stringify(out);
};
internal.webpageSource = `(${read})`;
