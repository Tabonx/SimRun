// webpage.js — what is on a web page. Its accessibility tree is in WebKit's own process, out of an app's reach, so
// web.m runs this function in the page instead (in a JavaScript world of its own: the page can't see it).
//
// Returns as JSON where on the page the view begins, on which sides the page has a scroller, and the elements a screen
// reader would stop at: { x, y, right, bottom, elements: [{ n, role, name, value, id, picks, states, box, seen }] }, in the
// page's points. `seen` is the part of the box that what it scrolls in doesn't cut off, and `picks` is true of a field for a
// date or a time. n names the DOM node for as long as it exists. With `act`, clicks the element with that n or scrolls it
// into view.
const read = (n, act) => {
  const nodes = globalThis.skyroomNodes ??= { number: new WeakMap(), byNumber: new Map(), last: Math.floor(Math.random() * 2 ** 50) };
  if (act) {
    const node = nodes.byNumber.get(n)?.deref(), e = node?.nodeType === Node.TEXT_NODE ? node.parentElement : node;
    if (act === 'click') {
      e?.focus?.();
      e?.click?.();
    } else {
      e?.scrollIntoView({ behavior: 'instant', block: 'center', inline: 'nearest' });
    }
    return JSON.stringify(!!e?.isConnected);
  }
  nodes.byNumber.clear();
  const out = [];
  const tidy = s => (s ?? '').replace(/\s+/g, ' ').trim();
  const roles = { A: e => e.hasAttribute('href') && 'link', BUTTON: 'button', SUMMARY: 'button', SELECT: 'combobox', TEXTAREA: 'textbox',
                  H1: 'heading', H2: 'heading', H3: 'heading', H4: 'heading', H5: 'heading', H6: 'heading',
                  IMG: e => e.alt !== '' && 'image', VIDEO: 'element', AUDIO: 'element',
                  INPUT: e => ({ button: 'button', submit: 'button', reset: 'button', image: 'button', file: 'button', color: 'button',
                                 checkbox: 'checkbox', radio: 'radio', range: 'slider', search: 'searchbox', hidden: null })[e.type] ??
                                (e.type === 'hidden' ? null : 'textbox') };
  const aria = { button: 'button', link: 'link', heading: 'heading', img: 'image', image: 'image', textbox: 'textbox', searchbox: 'searchbox',
                 switch: 'switch', checkbox: 'checkbox', radio: 'radio', menuitemcheckbox: 'checkbox', slider: 'slider', spinbutton: 'textbox',
                 combobox: 'combobox', tab: 'tab', menuitem: 'button', option: 'button' };
  const roleOf = e => {
    const explicit = aria[e.getAttribute('role')];
    if (explicit) {
      return /^(INPUT|TEXTAREA)$/.test(e.tagName) && ['button', 'combobox'].includes(explicit) ? 'textbox' : explicit;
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
    return tidy(by.join(' ')) || tidy(e.getAttribute('aria-label')) || tidy(e.alt) || tidy([...(e.labels ?? [])].map(l => l.innerText.replace(e.innerText, '')).join(' ')) ||
           (e.tagName === 'INPUT' && role === 'button' ? tidy(e.value) || tidy(e.type) : '') ||
           (field || e.tagName === 'SELECT' ? tidy(e.placeholder) : tidy(e.innerText) || tidy(e.querySelector?.('[alt]')?.alt)) || tidy(e.title);
  };
  const valueOf = (e, role) => {
    if (['switch', 'checkbox', 'radio'].includes(role)) {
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
  const cut = (a, b) => {
    const x = Math.max(a.x, b.x), y = Math.max(a.y, b.y);
    return { x, y, width: Math.max(0, Math.min(a.x + a.width, b.x + b.width) - x), height: Math.max(0, Math.min(a.y + a.height, b.y + b.height) - y) };
  };
  const boxOf = (rect, at) => ({ x: rect.x + at.x, y: rect.y + at.y, width: rect.width, height: rect.height });
  // `at` is where a document is and what cuts its elements off: `clip` those in the flow, `placed` those positioned
  // absolutely, `frame` those fixed to the screen
  const add = (node, role, rect, at, more) => {
    if (rect.width < 1 || rect.height < 1 || out.length >= 3000) {
      return;
    }
    let n = nodes.number.get(node);
    if (!n) {
      nodes.number.set(node, n = ++nodes.last);
    }
    nodes.byNumber.set(n, new WeakRef(node));
    const box = boxOf(rect, at);
    out.push({ n, role, box, seen: cut(box, at.clip), ...more });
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
    at = style.position === 'fixed' ? { ...at, clip: at.frame } : style.position === 'absolute' ? { ...at, clip: at.placed } : at;
    if (style.visibility === 'visible') {
      const role = roleOf(e);
      if (role && !(role === 'heading' && e.querySelector('a[href], button, input'))) {
        const pressed = e.getAttribute('aria-selected') ?? e.getAttribute('aria-pressed') ?? e.getAttribute('aria-current');
        add(e, role, e.getBoundingClientRect(), at, { name: nameOf(e, role), value: valueOf(e, role), id: e.id, picks: /^(date|datetime-local|month|time|week)$/.test(e.type),
          selected: !!pressed && pressed !== 'false', disabled: e.disabled === true || e.getAttribute('aria-disabled') === 'true',
          focused: e.ownerDocument.hasFocus() && e.getRootNode().activeElement === e });
        return;
      }
      if (e.tagName === 'IFRAME' || e.tagName === 'FRAME') {
        const inside = e.contentDocument?.body, r = e.getBoundingClientRect();   // null for another site's page
        if (inside) {
          const frame = cut(boxOf(r, at), at.clip);
          visit(inside, { x: at.x + r.x + e.clientLeft, y: at.y + r.y + e.clientTop, clip: frame, placed: frame, frame });
        }
        return;
      }
    }
    if (style.overflow !== 'visible' && !/^(inline|contents)$/.test(style.display) && e !== e.ownerDocument.body) {   // the body's is the page's
      at = { ...at, clip: cut(boxOf(e.getBoundingClientRect(), at), at.clip) };
    }
    if (style.position !== 'static' || style.transform !== 'none') {
      at = { ...at, placed: at.clip };
    }
    if (e.tagName === 'SLOT' && e.assignedNodes().length) {
      e.assignedNodes().forEach(k => visit(k, at));
    } else {
      (e.shadowRoot ?? e).childNodes.forEach(k => visit(k, at));
    }
  };
  if (document.body) {
    const all = { x: -1e7, y: -1e7, width: 2e7, height: 2e7 };
    visit(document.body, { x: scrollX, y: scrollY, clip: all, placed: all, frame: all });
  }
  const view = globalThis.visualViewport, root = document.documentElement;
  const scrolls = (axis, length, seen) => length > Math.ceil(seen) && ![root, document.body].some(e => e && getComputedStyle(e)[`overflow${axis}`] === 'hidden');
  return JSON.stringify({ x: view.pageLeft, y: view.pageTop, elements: out,
                          right: scrolls('Y', root?.scrollHeight, view.height), bottom: scrolls('X', root?.scrollWidth, view.width) });
};
internal.webpageSource = `(${read})`;
