// check: app=WebTest
// check: covers=src/script/js/webpage.js,src/script/js/locator.js
// fill() sets a field for a date or a time on a web page, which then hears of it as from a person, or says what it takes.
await web.waitFor('h1');
await web.evaluate(() => {
  document.body.style = 'padding: 60px 10px';
  document.body.innerHTML = `<form>${['date', 'time', 'datetime-local', 'month', 'week'].map(type => `<p><input type=${type} aria-label=${type}>`).join('')}
    <p><input type=date aria-label=printed value=2026-01-02 readonly></form><p id=heard>`;
  for (const type of ['input', 'change']) {
    document.querySelector('form').addEventListener(type, e => heard.textContent += `${type} ${e.target.value}. `);
  }
});
const field = name => app.getByRole('textbox', { name, exact: true });
const value = name => web.evaluate(name => document.querySelector(`[aria-label=${name}]`).value, name);
const heard = () => web.evaluate(() => heard.textContent);
const fails = async (f, message) => expect(await f().then(() => 'nothing', e => e.message)).toMatch(message);

await field('date').fill('2027-03-04');
expect([await value('date'), await heard()]).toEqual(['2027-03-04', 'input 2027-03-04. change 2027-03-04. ']);
await field('date').fill('2027-03-04');
await fails(() => field('date').fill('4. 3. 2027'), /textbox "date".* takes YYYY-MM-DD, not "4\. 3\. 2027"/);
await fails(() => field('printed').fill('2027-03-04'), /is read-only/);
expect([await value('date'), await value('printed')]).toEqual(['2027-03-04', '2026-01-02']);
expect(await heard()).toBe('input 2027-03-04. change 2027-03-04. ');
await field('date').fill('');
expect([await value('date'), await heard()]).toEqual(['', 'input 2027-03-04. change 2027-03-04. input . change . ']);

for (const [name, text, format] of [['time', '13:45', /takes HH:MM,/], ['datetime-local', '2027-03-04T13:45', /takes YYYY-MM-DDTHH:MM,/],
                                    ['month', '2027-03', /takes YYYY-MM,/], ['week', '2027-W09', /takes YYYY-Www,/]]) {
  await fails(() => field(name).fill('soon'), format);
  await field(name).fill(text);
  expect(await value(name)).toBe(text);
}

await web.evaluate(() => { document.querySelector('[aria-label=date]').onchange = () => alert('Closed on Sundays'); });
await field('date').fill('2027-03-07');
await expect(app.getByText('Closed on Sundays')).toBeVisible();
await app.getByRole('button', { name: 'OK' }).tap();
expect([await value('date'), (await heard()).match(/\S+ 2027-03-07/g)]).toEqual(['2027-03-07', ['input 2027-03-07', 'change 2027-03-07']]);

await web.evaluate(() => document.querySelector('form').innerHTML = `<fieldset disabled>${document.querySelector('form').innerHTML}</fieldset>`);
await fails(() => field('time').fill('13:45', { timeout: 300 }), /is disabled/);
