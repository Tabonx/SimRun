// check: app=Lists timeout=120
// check: covers=src/script/js/snapshot.js,src/sim/shims/app/script/ui.m
// What a snapshot says about the rows that don't exist yet: as many as are missing, and no number where it can't be known.
const show = async (kind, rows) => {
  objc.send('Page', 'show:rows:', kind, rows);
  await app.waitForIdle();
  const text = await app.snapshot({ all: true });
  const [, n = 0] = /\((\d+) more rows? below: app\.scrollTo\(locator\) gets there\)/.exec(text) ?? [];
  return { text, listed: text.match(/"Row \d+"/g)?.length ?? 0, more: Number(n), on: text.includes('\n(it scrolls on below, past what is listed: ') };
};

let footers = 0;
for (const kind of ['list', 'table', 'table with a footer', 'above a panel', 'around a text']) {
  const counts = [];
  for (let rows = 8; rows <= 18; rows++) {
    const { text, listed, more, on } = await show(kind, rows);
    const footer = kind === 'table with a footer' && !more && !text.includes('"Delete account"');
    if (listed + more !== rows || on !== footer) {
      throw new Error(`${kind}: ${rows} rows, ${listed} listed, ${more} more\n${text}`);
    }
    counts.push(more);
    footers += footer;
  }
  expect(counts).toContain(0);
  expect(counts).toContain(1);
}
expect(footers).toBeGreaterThan(0);

await show('table', 24);
await app.scrollToEnd();
const above = (await app.snapshot({ all: true })).match(/"Row \d+"/g);
expect(await app.snapshot()).toMatch(new RegExp(`\\n\\(${24 - above.length} more rows above: app\\.scrollTo\\(locator, \\{ edge: "top" \\}\\) gets there\\)$`));

const chat = await show('chat', 24);
expect(chat.text).toContain(`(${24 - chat.listed} more rows above: app.scrollTo(locator, { edge: "top" }) gets there)`);
await app.scrollTo(app.getByText('Row 23', { exact: true }), { edge: 'top' });

for (const [kind, rows, scrolls] of [['grid', 60, true], ['shelves', 9, true], ['text', 1, false], ['wheel', 30, false]]) {
  const { text, more, on } = await show(kind, rows);
  if (more || on !== scrolls) {
    throw new Error(`${kind}: ${text}`);
  }
}

objc.send('Page', 'showLateRows');   // none is passed, on the way down or up
await app.scrollTo(app.getByText('Late 61'));
await app.scrollTo(app.getByText('Late 21'), { edge: 'top' });
