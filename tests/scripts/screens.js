// screens.js — opens everything the first screen has a button for, and prints a full snapshot of each, without refs
// (ax-same.sh compares two runs).

const print = async title => console.log(`== ${title}\n${(await app.snapshot({ all: true })).replace(/^( *)e\d+ /gm, '$1')}`);
const close = ['Cancel', 'Close sheet', 'Close first', 'Close cover', 'Popover button', 'Copy', 'Go', 'Name', 'Done', 'OK'];

await print('first screen');
const names = async () => (await app.ax.elements({ all: true })).filter(e => e.role === 'button' && e.name && !e.disabled).map(e => e.name);
const home = await names();
for (const name of new Set(home)) {
  const button = app.getByRole('button', { name, exact: true }).first();
  try {
    await button.tap({ timeout: 3000 });
    await sleep(1000);
    await print(name);
    const back = app.getByTestId('BackButton'), seen = await names();
    const way = await back.count() === 1 ? back : close.filter(c => seen.includes(c)).map(c => app.getByRole('button', { name: c, exact: true }).first())[0];
    if (way && !(await button.count())) {
      await way.tap({ timeout: 3000 });
      await sleep(500);
    }
  } catch (e) {
    console.log(`== ${name}: ${e.message.split('\n')[0].replace(/\be\d+ /g, '')}`);
  }
}
