// check: app=RowsTest timeout=180 parts=reloaded,diffable,swiftui,alike,others
// check: covers=src/script/js/,src/script/refs.m,src/sim/shims/app/script/
// A ref never names another row than the one it was given for, whatever a list does with its cells. It is that row or gone.
const range = (from, to) => Array.from({ length: to - from }, (_, i) => from + i);
const show = async (kind, rows, count = 0, silent = false) => {
  objc.send('Probe', 'show::::', kind, rows, count, silent);
  await app.waitForIdle();
};
const both = [app.getByRole('button', { name: 'Use' }), app.getByRole('text', { name: 'Jar' })];
const look = async () => {   // ref -> role and number of its row
  const all = (await Promise.all(both.map(alike => alike.all()))).flat();
  return new Map((await Promise.all(all.map(one => one.info()))).map(({ ref, role, value }) => [ref, `${role} ${value}`]));
};

const steps = {   // [rows before, what happens], with a name that the rows had in no other step
  nothing: [range(10, 40), () => app.snapshot()],
  change: [range(10, 40), (kind, name) => show(kind, range(10, 40), name + 1)],
  filter: [range(10, 40), (kind, name) => show(kind, range(12, 14), name)],
  'one of many': [range(10, 40), (kind, name) => show(kind, [35], name)],
  'many for one': [[10], (kind, name) => show(kind, range(20, 30), name)],
  'another for many': [range(10, 40), (kind, name) => show(kind, [50], name)],
  'one for one': [[10], (kind, name) => show(kind, [20], name)],
  reorder: [range(10, 40), (kind, name) => show(kind, range(10, 40).reverse(), name)],
  swipe: [range(10, 40), () => app.swipe(60, 600, 60, 350)],
  scroll: [range(10, 40), () => app.scrollToEnd()],
  'scroll and back': [range(10, 40), async () => {
    await app.scrollToEnd();
    await app.snapshot();
    await app.scrollToEnd({ edge: 'top' });
  }],
};
const stacks = ['lazy stack', 'stack', 'recycled'], reloaded = ['table', 'collection'];   // the cells of `reloaded` are all asked for again
const kinds = { reloaded, diffable: ['diffable table', 'diffable collection'], swiftui: ['list', ...stacks] }, all = Object.values(kinds).flat();
const buttons = async () => Promise.all((await both[0].all()).map(one => one.info()));
let name = 0;
for (const kind of kinds[PART] ?? []) {
  for (const [step, [rows, happen]] of Object.entries(steps)) {
    if (stacks.includes(kind) && step === 'one for one') {   // nothing tells that it is another row
      continue;
    }
    name += 2;
    await show('', []);
    await show(kind, rows, name);
    const before = await look();
    expect(before.size, `${kind}, ${step}: elements`).toBeGreaterThanOrEqual(Math.min(rows.length, 10) * 2);
    await happen(kind, name);
    const after = await look(), kept = [...before].filter(([ref]) => after.has(ref));
    expect(kept.filter(([ref, was]) => after.get(ref) !== was).map(([ref, was]) => `${ref}: ${was} is now ${after.get(ref)}`), `${kind}, ${step}`).toEqual([]);
    if (['nothing', 'swipe'].includes(step) || (step === 'filter' && !reloaded.includes(kind)) || (step === 'change' && ['diffable table', 'diffable collection', 'list'].includes(kind))) {
      const there = new Set(after.values()), buttons = all => all.filter(([, was]) => was.startsWith('button'));
      const still = buttons([...before]).filter(([, was]) => there.has(was));
      expect(still.length, `${kind}, ${step}: rows that are still there`).toBeGreaterThan(0);
      expect(buttons(kept).length, `${kind}, ${step}: refs that last`).toBe(still.length);
    }
    const [ref, was] = [...before].find(([, was]) => was.startsWith('button'));
    if (await app.ref(ref).tap({ timeout: 100 }).then(() => true, () => false)) {
      expect(`button ${objc.send('Probe', 'used')}`, `${kind}, ${step}: what ${ref} pressed`).toBe(was);
    }
  }
}

if (PART === 'alike') {
  // rows that say the same: only what a button does tells them apart
  for (const kind of all) {
    await show('', []);
    await show(kind, range(10, 40), name += 2, true);
    const refs = await Promise.all((await both[0].all()).slice(0, 5).map(async one => (await one.info()).ref));
    await show(kind, range(10, 40).reverse(), name, true);
    for (const [i, ref] of refs.entries()) {
      if (await app.ref(ref).tap({ timeout: 100 }).then(() => true, () => false)) {
        expect(objc.send('Probe', 'used'), `${kind}, alike: what ${ref} pressed`).toBe(10 + i);
      }
    }
  }

  // two rows that say the same, 11 and 111: the ref of one never presses the other, in none of its cells
  const far = [...range(10, 13), ...range(14, 50)];
  for (const kind of [...all.filter(kind => !stacks.includes(kind)), 'shelf']) {
    for (const [rows, then] of [[[10, 11, 12, 13], [11, 111, 10, 12]], [[10, 11, 12, 13], [111, 11, 10, 12]], [[...far, 111], [111, ...far].reverse()],
                                [range(10, 40), [...range(20, 40), ...range(10, 20)]], [[10, 11, 12], [110, 111, 13]], [[10, 11, 12], [110, 11, 12]], [[10, 11, 12, 111], [10, 111, 13, 14]]]) {
      await show('', []);
      await show(kind, rows, name += 2);
      const before = await buttons();
      await show(kind, then, name);
      for (const [i, { ref }] of before.slice(0, 5).entries()) {
        if (await app.ref(ref).tap({ timeout: 100 }).then(() => true, () => false)) {
          expect(objc.send('Probe', 'used'), `${kind}, ${rows} then ${then}: what ${ref} pressed`).toBe(rows[i]);
        }
      }
    }
  }
}
if (PART === 'alike' || kinds[PART]) {
  return;
}
expect(PART).toBe('others');

// cells that are filled anew by their place, with other rows
for (const kind of ['table by place', 'collection by place']) {
  await show('', []);
  await show(kind, range(10, 40), name += 2);
  const before = await buttons();
  await show(kind, range(20, 50), name);
  expect((await buttons())[0].value).toBe('20');
  for (const { ref } of before.slice(0, 5)) {
    expect(await app.ref(ref).tap({ timeout: 100 }).catch(e => e.message), `${kind}: ${ref}`).toMatch(/is gone/);
  }
}

// one row that changed leaves the others their refs, if the list knows its rows
for (const kind of ['diffable table', 'diffable collection', 'list']) {
  await show('', []);
  await show(kind, range(10, 40), name += 2);
  const before = await look();
  await show(kind, [10, 11, 50, ...range(13, 40)], name);
  const after = await look();
  expect([...before].filter(([ref, was]) => after.get(ref) === was).length, `${kind}, one row changed`).toBeGreaterThanOrEqual(before.size - 2);
}

// a list in a table's row, which the table's cell hands out without it
await show('', []);
await show('shelf', range(10, 40), name += 2);
const tiles = await look();
const { frame } = await both[0].first().info();
await app.swipe(350, frame.y + 20, 20, frame.y + 20);
await app.waitForIdle();
const swiped = await look();
expect([...swiped.keys()].some(ref => !tiles.has(ref))).toBe(true);
expect([...tiles].filter(([ref, was]) => swiped.has(ref) && swiped.get(ref) !== was)).toEqual([]);

// a web page in a row: two nodes look alike, and both are others once the cell is another row, or the page has new ones
await show('', []);
await show('pages', range(10, 13), name += 2);
const nodes = app.getByRole('button', { name: 'Open' });
const refs = async () => {
  await expect(nodes).toHaveCount(6);
  return Promise.all((await nodes.all()).map(async node => (await node.info()).ref));
};
const first = await refs();
expect(new Set(first).size).toBe(6);
await app.snapshot();
expect(await refs()).toEqual(first);
await show('pages', range(20, 23), name);
const second = await refs();
expect(second.filter(ref => first.includes(ref)), 'pages in cells of other rows').toEqual([]);
await web.evaluate(() => { document.body.innerHTML = document.body.innerHTML; });
await expect(nodes).toHaveCount(6);
expect((await refs()).filter(ref => second.includes(ref)).length, 'after one of the three pages made its nodes anew').toBe(4);

await show('list', range(10, 20), name += 2);
const { ref } = await both[0].first().info(), start = Date.now();
await show('list', range(11, 20), name);
const error = await app.ref(ref).tap().catch(e => e.message);
expect(error).toMatch(/^tap: e\d+ button "Use" #"use \d+" is gone: .*app\.snapshot\(\) has the new refs\. Of that role: e\d+ button "Use" value="11"/);
expect(Date.now() - start).toBeLessThan(3000);

// a filter that nothing matches yet isn't a ref that is gone
const there = (await both[0].first().info()).ref;
expect(await app.ref(there).filter({ hasText: 'Nowhere' }).tap({ timeout: 300 }).catch(e => e.message)).not.toContain('is gone');
