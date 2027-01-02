// audit.js — app.audit(): what is surely wrong on the screen, a line for each with the locator of the element and what was measured
// (docs/scripting.md). A false one is worse than a missing one, since an agent would change good code for it. So the limits are where
// nothing of iOS and macOS themselves is.

const leastContrast = 2.5;   // the system's gray is at 2.9 on its glass
const leastTouch = 28;       // the least in Apple's guidelines. Under their 44 are its own steppers and buttons

const fields = new Set(['textbox', 'searchbox', 'combobox']);
const controls = new Set([...fields, 'button', 'link', 'switch', 'checkbox', 'radio', 'slider', 'tab', 'spinbutton']);

const holds = ({ x, y, width, height }, [px, py]) => px >= x && px < x + width && py >= y && py < y + height;
const middle = ({ x, y, width, height }) => [x + width / 2, y + height / 2];
const area = ({ width, height }) => width * height;
// What is in a field is UIKit's and AppKit's: a placeholder, faint on purpose, and the button that clears it.
const inField = (frame, all) => all.some(e => fields.has(e.role) && holds(e.frame, middle(frame)));

// The dots that tell the page, and the arrow of a button with a menu. No app names those.
const isSystems = ({ role, traits }) => (role === 'slider' && traits.includes('updatesFrequently')) || (traits.includes('AXMenuButton') && traits.includes('AXSegment'));

const unnamed = e => controls.has(e.role) && !e.name && !(fields.has(e.role) && e.value) && !isSystems(e) && 'has no name for VoiceOver';

const small = (e, all) => {
  const { width, height } = e.frame;
  if (e.role !== 'button' || e.disabled || Math.min(width, height) >= leastTouch || area(e.visibleFrame) < area(e.frame) - 1 || inField(e.frame, all)) {
    return false;
  }
  const size = native.ax.touchSize(e.ref, leastTouch);
  const few = ['width', 'height'].filter(side => size?.[side] < leastTouch).map(side => `${size[side]} points of ${side}`);
  return few.length > 0 && `takes touches only in ${few.join(' and ')}, at least ${leastTouch} are needed and 44 are good`;
};

const faint = (e, { contrast, color, background }) => contrast < leastContrast && !e.disabled && e.role !== 'image' &&
  `has a text with the contrast ${contrast}, ${color} on ${background}, and WCAG wants 4.5, or 3 if it is large`;

// Only the title of a control: a text by itself, or one of several in a row or a card, may be cut on purpose.
const cut = (e, text) => text.cut && controls.has(e.role) && !/…|\.\.\.|, /.test(e.name) && 'has a title that doesn\'t fit, it is cut with "…"';

const look = async () => {
  const { texts } = await internal.ask('audit', { texts: true });
  const elements = await internal.collect(), all = internal.withParts(elements).filter(e => e.visible);
  const found = new Map(all.map(e => [e, new Set([unnamed(e), small(e, all)])]));
  const smallestFirst = [...all].sort((a, b) => area(a.visibleFrame) - area(b.visibleFrame));
  for (const text of texts.filter(text => !inField(text, all))) {
    const e = smallestFirst.find(e => holds(e.visibleFrame, middle(text)));
    found.get(e)?.add(faint(e, text)).add(cut(e, text));
  }
  return all.filter(e => !native.ax.isOnKeyboard(e.ref)).flatMap(e => [...found.get(e)].filter(Boolean).map(problem => `app.${internal.locatorOf(e, elements)} ${problem}`));
};

internal.audit = async () => {
  const still = await internal.waitForIdle();
  await internal.ready();
  const found = await look();
  if (still || !found.length) {
    return found;
  }
  await internal.sleep(500);   // a text that fades in is faint for a moment
  const later = await look();
  return found.filter(line => later.includes(line));
};
