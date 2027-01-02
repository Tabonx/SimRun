// webpage.js — what is on a web page. Its accessibility tree is in WebKit's own process, out of an app's reach, so
// web.m runs this function in the page instead (in a JavaScript world of its own: the page can't see it).
//
// Returns as JSON where on the page the view begins, on which sides the page has a scroller, whether it is empty but may still be filled, and
// the elements a screen reader would stop at: { x, y, right, bottom, filling, elements: [{ n, role, name, value, id, domId, states, box, seen }] }, in the
// page's points. `seen` is the part of the box that what it scrolls in doesn't cut off, `id` the test ID or else the `id` attribute,
// which `domId` always is. n names the DOM node for as long as it exists. With `act`, clicks the element with that n, scrolls it into
// view, tells whether it is a field that is only read, tries a value on a field for a date or a time, sets it there, or tells at which
// of the points, in parts of its box, it takes a click ("reach").
const read = (n, act, ...more) => {
  const nodes = globalThis.skyroomNodes ??= { number: new WeakMap(), byNumber: new Map(), last: Math.floor(Math.random() * 2 ** 50) };
  // A framework puts "Count: " and "3" next to each other as two texts, with a comment between them: they are one.
  const isText = node => node?.nodeType === Node.TEXT_NODE;
  const beside = (node, way) => {
    do {
      node = node[way];
    } while (node?.nodeType === Node.COMMENT_NODE);
    return isText(node) ? node : null;
  };
  const textsFrom = node => {
    const texts = [];
    for (; node; node = beside(node, 'nextSibling')) {
      texts.push(node);
    }
    return texts;
  };
  const rectOf = node => {
    const range = node.ownerDocument.createRange(), last = textsFrom(node).at(-1);
    range.setStart(node, 0);
    range.setEnd(last, last.length);
    return range.getBoundingClientRect();
  };
  // { free: the index of the first point where the element takes a click itself }, or { over: what is in the way as CSS has it, n: its number
  // if it has one, inside: the numbers in it }. A text, a heading or an image doesn't `act`: a click on what it is in is as good.
  const reach = (node, e, points, acts) => {
    const around = e => e.assignedSlot ?? e.parentNode ?? e.host;
    const other = e => e.localName === 'label' ? e.control : e.localName === 'map' ? [...e.ownerDocument.images].find(i => i.useMap === `#${e.name}`) : null;
    const chain = e => e ? [e, other(e), ...chain(around(e))].filter(Boolean) : [];
    const takesClicks = e => e.nodeType === Node.ELEMENT_NODE && getComputedStyle(e).pointerEvents !== 'none';
    const hitAt = (root, x, y) => {
      const hit = root.elementFromPoint(x, y);   // in a shadow also its host
      return hit?.shadowRoot && hit.shadowRoot !== root ? hitAt(hit.shadowRoot, x, y) ?? hit : hit;
    };
    const coverAt = ([x, y]) => {
      x = box.x + x * box.width;
      y = box.y + y * box.height;
      for (let own = e; ;) {
        const hit = hitAt(own.ownerDocument, x, y), mine = chain(own), frame = own.ownerDocument.defaultView.frameElement;
        if (hit && !chain(hit).includes(mine.find(takesClicks)) && (own !== e || acts || !mine.includes(hit))) {
          return { hit, mine };
        }
        if (!frame) {
          return null;
        }
        const r = frame.getBoundingClientRect();
        x += r.x + frame.clientLeft;
        y += r.y + frame.clientTop;
        own = frame;
      }
    };
    const box = node === e ? e.getBoundingClientRect() : rectOf(node), covers = points.map(coverAt), free = covers.indexOf(null);
    if (free >= 0) {
      return { free };
    }
    const { hit, mine } = covers.find(({ hit, mine }) => !mine.includes(hit)) ?? covers[0], over = chain(hit);
    const top = over.slice(0, over.findIndex(e => mine.includes(e))).findLast(e => e.nodeType === Node.ELEMENT_NODE);
    const name = ({ localName, id, classList }) => [localName, id && `#${id}`, ...[...classList].map(name => `.${name}`)].join('').slice(0, 80);
    return top ? { over: name(top), n: over.map(e => nodes.number.get(e)).find(n => nodes.byNumber.has(n)),
                   inside: [...nodes.byNumber].filter(([, known]) => chain(known.deref()).includes(top)).map(([n]) => n) } : { over: name(hit), inside: [] };
  };
  if (act) {
    const node = nodes.byNumber.get(n)?.deref(), e = node?.nodeType === Node.TEXT_NODE ? node.parentElement ?? node.getRootNode().host : node;
    if (act === 'click') {
      e?.focus?.();
      e?.click?.();
    } else if (act === 'isReadOnly') {
      return JSON.stringify({ readOnly: e?.readOnly === true });
    } else if (act === 'tryDate') {   // no problem: undefined of another field, or else ""
      const format = { date: 'YYYY-MM-DD', time: 'HH:MM', 'datetime-local': 'YYYY-MM-DDTHH:MM', month: 'YYYY-MM', week: 'YYYY-Www' }[e?.type];
      if (!format || e.readOnly) {
        return JSON.stringify({ problem: format && 'is read-only' });
      }
      const [text] = more, before = e.value;
      e.value = text;
      const { value } = e;
      e.value = before;
      return JSON.stringify(text && !value ? { problem: `takes ${format}, not ${JSON.stringify(text)}` } : { problem: '', changes: value !== before });
    } else if (act === 'setDate' && e) {
      [e.value] = more;
      e.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
      e.dispatchEvent(new Event('change', { bubbles: true }));
    } else if (act === 'reach') {
      return JSON.stringify(e?.isConnected ? reach(node, e, ...more) : {});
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
                  IMG: e => e.alt !== '' && 'image', VIDEO: 'element', AUDIO: 'element', PROGRESS: 'progressbar', METER: 'progressbar',
                  INPUT: e => ({ button: 'button', submit: 'button', reset: 'button', image: 'button', file: 'button', color: 'button',
                                 checkbox: 'checkbox', radio: 'radio', range: 'slider', search: 'searchbox', hidden: null })[e.type] ??
                                (e.type === 'hidden' ? null : 'textbox') };
  const aria = { button: 'button', link: 'link', heading: 'heading', img: 'image', image: 'image', textbox: 'textbox', searchbox: 'searchbox',
                 switch: 'switch', checkbox: 'checkbox', radio: 'radio', menuitemcheckbox: 'checkbox', slider: 'slider', spinbutton: 'textbox',
                 combobox: 'combobox', tab: 'tab', menuitem: 'button', option: 'button', menuitemradio: 'radio',
                 progressbar: 'progressbar', meter: 'progressbar' };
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
  // what is drawn in it: a slot has what was put into it, a host its shadow
  const inside = e => {
    const put = e.assignedNodes?.() ?? [];
    return [...(put.length ? put : (e.shadowRoot ?? e).childNodes)];
  };
  const findIn = (e, selector) => inside(e).flatMap(k => k.nodeType !== Node.ELEMENT_NODE ? [] : k.matches(selector) ? [k] : findIn(k, selector) ?? [])[0];
  const textOf = (e, without) => {
    if (!e.contains(without) && ![e, ...e.querySelectorAll('*')].some(k => k.assignedNodes || k.shadowRoot)) {   // which innerText leaves out
      return e.innerText ?? '';
    }
    const shown = getComputedStyle(e).visibility === 'visible';
    return inside(e).map(k => {
      if (k === without) {
        return ' ';
      }
      if (k.nodeType !== Node.ELEMENT_NODE) {
        return shown && k.nodeType === Node.TEXT_NODE ? k.data : '';
      }
      const { display } = getComputedStyle(k), apart = /^(inline|contents)/.test(display) && k.localName !== 'br' ? '' : ' ';
      return display === 'none' ? '' : apart + textOf(k, without) + apart;
    }).join('');
  };
  const nameOf = (e, role) => {
    const by = (e.getAttribute('aria-labelledby') ?? '').split(/\s+/).map(id => id && e.getRootNode().getElementById?.(id)?.textContent);
    const field = role === 'textbox' || role === 'searchbox';
    return tidy(by.join(' ')) || tidy(e.getAttribute('aria-label')) || tidy(e.alt) || tidy([...(e.labels ?? [])].map(l => textOf(l, textOf(e) ? e : null)).join(' ')) ||
           (e.tagName === 'INPUT' && role === 'button' ? tidy(e.value) || tidy(e.type) : '') ||
           (field || e.tagName === 'SELECT' ? tidy(e.placeholder) : tidy(textOf(e)) || tidy(findIn(e, '[alt]')?.alt)) || tidy(e.title);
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
    if (role === 'progressbar') {
      return e.getAttribute('aria-valuetext') ?? e.getAttribute('value') ?? e.getAttribute('aria-valuenow') ?? '';
    }
    return role === 'slider' ? String(e.value ?? e.getAttribute('aria-valuenow') ?? '') : '';
  };
  const testIdOf = e => e.getAttribute('data-testid') || e.getAttribute('data-test-id');
  const withTestId = new Set();
  // An element that isn't listed itself gives its test ID to the only element in it, or to the one field beside its label.
  const pass = (id, inner) => {
    const fields = inner.filter(e => ['textbox', 'searchbox', 'combobox', 'slider', 'switch', 'checkbox', 'radio'].includes(e.role));
    const named = inner.length === 1 ? inner[0] : fields.length === 1 && inner.every(e => e === fields[0] || e.role === 'text') ? fields[0] : null;
    if (named && !withTestId.has(named)) {
      named.id = id;
      withTestId.add(named);
    }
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
    out.push({ n, role, box, seen: cut(box, at.clip), domId: node.id ?? '', ...more });
    return out.at(-1);
  };
  const visit = (e, at) => {
    if (isText(e)) {
      const shown = e.ownerDocument.defaultView.getComputedStyle(e.parentElement ?? e.getRootNode().host).visibility === 'visible';
      const name = !shown || beside(e, 'previousSibling') ? '' : tidy(textsFrom(e).map(text => text.data).join(''));
      if (name) {
        add(e, 'text', rectOf(e), at, { name });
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
      if (role && !(role === 'heading' && findIn(e, 'a[href], button, input'))) {
        const pressed = e.getAttribute('aria-selected') ?? e.getAttribute('aria-pressed') ?? e.getAttribute('aria-current');
        const added = add(e, role, e.getBoundingClientRect(), at, { name: nameOf(e, role), value: valueOf(e, role), id: testIdOf(e) || e.id,
          selected: !!pressed && pressed !== 'false', disabled: e.matches(':disabled') || e.getAttribute('aria-disabled') === 'true',
          focused: e.ownerDocument.hasFocus() && e.getRootNode().activeElement === e });
        if (testIdOf(e)) {
          withTestId.add(added);
        }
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
    const before = out.length, id = testIdOf(e);
    inside(e).forEach(k => visit(k, at));
    if (id) {
      pass(id, out.slice(before));
    }
    const [text, ...others] = out.slice(before);   // what has other elements in it may have more of them a moment later
    if (e.id && text?.role === 'text' && !others.length && nodes.byNumber.get(text.n).deref()?.parentNode === e) {
      text.domId = e.id;
      text.id ||= e.id;
    }
  };
  if (document.body) {
    const all = { x: -1e7, y: -1e7, width: 2e7, height: 2e7 };
    visit(document.body, { x: scrollX, y: scrollY, clip: all, placed: all, frame: all });
  }
  const view = globalThis.visualViewport, root = document.documentElement;
  const scrolls = (axis, length, seen) => length > Math.ceil(seen) && ![root, document.body].some(e => e && getComputedStyle(e)[`overflow${axis}`] === 'hidden');
  // whether it is empty only for a moment yet, and a framework may still fill it
  const isEmpty = !out.length && ![...document.querySelectorAll('img, svg, canvas, video, iframe, object, embed')].some(e => e.getBoundingClientRect().width);
  nodes.emptySince = isEmpty ? nodes.emptySince ?? Date.now() : null;
  return JSON.stringify({ x: view.pageLeft, y: view.pageTop, elements: out, filling: isEmpty && Date.now() - nodes.emptySince < 2000,
                          right: scrolls('Y', root?.scrollHeight, view.height), bottom: scrolls('X', root?.scrollWidth, view.width) });
};
internal.webpageSource = `(${read})`;

const numberOf = e => Number(e.row?.split(' ').at(-1));   // in an iOS app after the row that the page is in
const ask = (e, ...call) => new Promise(resolve =>
  native.web.ask(e.groups.find(g => g.kind === 'webView').ref, `(${numberOf(e)}, ${JSON.stringify(call).slice(1, -1)})`, resolve));

internal.isReadOnly = async e => internal.isOnPage(e) && !!(await ask(e, 'isReadOnly'))?.readOnly;

// Sets the field e for a date or a time, whose picker takes no keys. false: it is no such field.
internal.setDate = async (e, text, what) => {
  const { problem, changes } = (internal.isOnPage(e) && await ask(e, 'tryDate', text)) || {};
  if (problem) {
    throw new Error(`fill: ${internal.describe(e)} ${problem}`);
  }
  if (problem === undefined) {
    return false;
  }
  internal.stir();
  internal.sent(what);
  if (changes) {
    await ask(e, 'setDate', text);   // no answer while the page shows an alert about it
  }
  return true;
};

// Where a click on the element e gets to it, as native.ax.tapPoint has it, or whether it does at the point `at`. Of one on a web page it asks
// the page too what lies over it.
internal.tapPoint = async (e, at) => {
  const p = native.ax.tapPoint(e.ref, at ? { ...at, width: 0, height: 0 } : e.visibleFrame), { frame: f } = e;
  if (!p?.points || !internal.isOnPage(e)) {
    return p;
  }
  const points = p.points.map(({ x, y }) => [(x - f.x) / f.width, (y - f.y) / f.height]);
  const acts = !['text', 'heading', 'image'].includes(e.role);
  const { free = 0, over, n, inside } = await ask(e, 'reach', points, acts) ?? {};
  if (!over) {
    return { ...p, ...p.points[free] };
  }
  const elements = internal.nodes(native.ax.collect(true)), known = n => elements.find(e => internal.isOnPage(e) && numberOf(e) === n);
  const there = inside.map(known).filter(Boolean), other = known(n) ?? there.find(e => ['button', 'link'].includes(e.role)) ?? there[0];
  const named = other && `${internal.describe(other)}, app.${internal.locatorOf(other, elements)}`;
  return { covered: !other ? `<${over}>` : numberOf(other) === n ? named : `<${over}> with ${named}` };
};
