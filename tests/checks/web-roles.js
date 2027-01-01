// check: app=WebTest
// check: covers=src/script/js/webpage.js,src/sim/shims/app/script/axweb.m,src/sim/shims/app/script/ax.m,src/script/web.m
// What is on a web page has the role that it has there, with its name and what is chosen in it.
await web.waitFor('h1');
await web.evaluate(() => {
  document.body.style = 'padding: 60px 10px; font-size: 14px';
  document.body.innerHTML = `<label><input type=checkbox checked>Gift</label>
    <input type=radio name=pay aria-label=Card checked><input type=radio name=pay aria-label=Cash>
    <div role=radiogroup><span role=radio aria-checked=true>Small</span> <span role=radio aria-checked=false>Large</span></div>
    <select aria-label=Size><option>Medium<option>Tall</select>
    <div role=tablist><span role=tab aria-selected=true>All</span></div>
    <progress aria-label=Busy></progress>
    <div role=menu><div role=menuitemradio aria-checked=true>By name</div></div><progress aria-label=Upload value=0.5></progress><div role=progressbar aria-label=Steps aria-valuetext="2 of 3"></div>`;
  document.querySelector('[aria-label=Steps]').style.height = '10px';
});
await expect(app.getByRole('progressbar')).toHaveCount(3);
const snapshot = (await app.snapshot()).replace(/^( *)e\d+ /gm, '$1');
expect(snapshot.slice(snapshot.indexOf('  checkbox')).trimEnd()).toBe(`
  checkbox "Gift" value="on"
  text "Gift"
  radio "Card" selected
  radio "Cash"
  radio "Small" selected
  radio "Large"
  combobox "Size" value="Medium"
  tab "All" selected
  progressbar "Busy"
  radio "By name" selected
  progressbar "Upload" value="0.5"
  progressbar "Steps" value="2 of 3"`.slice(1));
await app.getByRole('checkbox', { name: 'Gift' }).uncheck();
await app.getByRole('radio', { name: 'Cash' }).check();
await expect(app.getByRole('radio', { name: 'Card' })).not.toBeChecked();
await app.getByRole('combobox').tap();
await app.getByRole('button', { name: 'Tall' }).tap();
await expect(app.getByRole('combobox')).toHaveValue('Tall');
