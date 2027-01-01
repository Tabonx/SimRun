// check: app=MacTest timeout=180 macos any-runtime
// check: covers=src/mac/axweb.m,src/mac/ax.m,src/mac/input.m,src/mac/platform.m,src/script/web.m,src/script/js/
// A web page in a macOS app: a script finds, fills and sends a form by its roles, wherever the page is scrolled and zoomed to, and learns when a page
// can't be read.

const make = (name, ...init) => objc.send(objc.send(name, 'alloc'), ...init);
const open = ({ style = 15, configuration = make('WKWebViewConfiguration', 'init') } = {}) => {
  const window = make('NSWindow', 'initWithContentRect:styleMask:backing:defer:', { x: 100, y: 100, width: 400, height: 300 }, style, 2, false);
  const view = make('WKWebView', 'initWithFrame:configuration:', { x: 0, y: 0, width: 400, height: 300 }, configuration);
  objc.send(window, 'setReleasedWhenClosed:', false);
  objc.send(window, 'setTitle:', 'Web');
  objc.send(window, 'setContentView:', view);
  objc.send(window, 'makeKeyAndOrderFront:', null);
  return { view, load: html => objc.send(view, 'loadHTMLString:baseURL:', html, null), close: () => objc.send(window, 'close') };
};
const page = app.getByRole('window', { name: 'Web' });
const get = (role, name) => page.getByRole(role, { name, exact: true });
const button = name => get('button', name), field = name => get('textbox', name);
const shows = async expected => {
  const text = (await app.snapshot()).replace(/^( *)e\d+ /gm, '$1');
  expect(text.slice(text.indexOf('  webView'), text.indexOf('window "MacTest"')).trimEnd()).toBe(expected.slice(1));
};
const fails = async (f, re) => expect(await Promise.resolve().then(f).then(() => 'nothing', String)).toMatch(re);
const soon = { timeout: 300 };

await fails(() => web.title(), /no web view is on the screen/);

// ---- a form
const first = open();
first.load(`<title>Order</title><h1>Order</h1>
  <form onsubmit="event.preventDefault(); did.textContent = [mail.value, size.value, gift.checked, pay.value].join()">
    <label>Email <input id=mail placeholder="you@example.com"></label><label>Size <select id=size><option>Small<option>Large</select></label>
    <label><input type=checkbox id=gift>Gift</label><fieldset id=pay><input type=radio name=pay value=card aria-label=Card><input type=radio name=pay value=cash aria-label=Cash></fieldset>
    <input type=range aria-label=Tip value=30><input type=date aria-label=Due value=2026-01-02><button>Send</button><button disabled>Later</button>
  </form><p id=did>Nothing</p><script>Object.defineProperty(pay, 'value', { get: () => document.querySelector(':checked[name=pay]')?.value })</script>`);
await field('Email').fill('me@example.com');
await shows(`
  webView "Order":
    heading "Order"
    text "Email"
    textbox "Email" value="me@example.com" #mail focused
    text "Size"
    combobox "Size" value="Small" #size
    checkbox "Gift" value="off" #gift
    text "Gift"
    radio "Card"
    radio "Cash"
    slider "Tip" value="30"
    textbox "Due" value="2026-01-02"
    button "Send"
    button "Later" disabled
    text "Nothing"`);
await field('Email').fill('ann@example.com');
await get('checkbox', 'Gift').check();
await get('radio', 'Cash').check();
await get('combobox', 'Size').tap();
await app.getByRole('menuitem', { name: 'Large' }).tap();
await expect(get('combobox', 'Size')).toHaveValue('Large');
await button('Send').tap();
await expect(page.getByText('ann@example.com,Large,true,cash')).toBeVisible();
await field('Email').fill('');
await field('Email').type('joe');
await app.press('Enter');
await expect(page.getByText('joe,Large')).toBeVisible();
await expect(get('radio', 'Cash')).toBeChecked();
await expect(get('radio', 'Card')).not.toBeChecked();
await fails(() => button('Later').tap(soon), /is disabled/);
for (const e of [get('slider', 'Tip'), field('Due')]) {
  await fails(() => e.fill('40'), /is in a web page: set its value with web.evaluate\(\)/);
}
await fails(() => field('Name').fill('x', soon), /no element matches in e\d+ window "Web"/);
expect(await web.evaluate((a, b) => size.value + a + b, 1, 2)).toBe('Large12');
expect([await web.title(), await web.text('h1')]).toEqual(['Order', 'Order']);
await fails(() => web.evaluate('nowhere.at.all'), /nowhere/);

// ---- a ref stays with its element
const { ref } = await button('Send').info();
await web.evaluate(() => document.querySelector('form').prepend(Object.assign(document.createElement('button'), { textContent: 'New' })));
await expect(app.ref(ref)).toHaveText('Send');
await web.evaluate(() => document.querySelectorAll('button')[1].textContent = 'Go');
await expect(app.ref(ref)).toHaveText('Go');
await web.evaluate(() => document.querySelectorAll('button')[1].remove());
await fails(() => app.ref(ref).tap(soon), /no element matches/);
const later = await button('Later').info();
await web.evaluate(() => document.querySelector('button:disabled').hidden = true);
await expect(button('Later')).toHaveCount(0);
await web.evaluate(() => document.querySelector('button:disabled').hidden = false);
expect((await button('Later').info()).ref).toBe(later.ref);
await web.evaluate(() => document.querySelector('button:disabled').outerHTML = '<button id=go>Later</button>');
await fails(() => app.ref(later.ref).tap(soon), /no element matches/);
await web.evaluate(() => {
  document.body.innerHTML = ['Ann', 'Bob'].map(name => `<p>${name} <button onclick="document.title = '${name} deleted'">Delete</button></p>`).join('');
  onfocus = () => document.querySelector('p')?.remove();
});
const ann = await button('Delete').first().info();
await app.getByRole('textbox', { name: 'Note' }).click();
await fails(() => app.ref(ann.ref).tap({ timeout: 2000 }), /no element matches/);   // brings the window to the front, which removes it
await expect(button('Delete')).toHaveCount(1);
expect(await web.title()).toBe('Order');
const old = await Promise.all((await page.getByRole('button').all()).map(async b => (await b.info()).ref));
first.load('<title>Next</title><button>New</button><button id=go>Delete</button><button>Three</button>');
await button('Three').waitFor();
for (const name of ['New', 'Delete', 'Three']) {
  expect(old).not.toContain((await button(name).info()).ref);
}

// ---- where things are: the page tells how far from the middle of the button a click came, which WebKit rounds to 2 points on a zoomed page
const places = `<style>body { margin: 0; width: 1500px; height: 2000px } button { position: absolute; width: 60px; height: 20px }</style>
  <button style="left: 10px; top: 10px">A</button><button style="left: 300px; top: 250px">B</button><button style="left: 900px; top: 1500px">C</button>
  <script>onclick = e => { const r = e.target.getBoundingClientRect(); hit = [e.isTrusted, e.target.textContent, Math.hypot(e.clientX - r.x - r.width / 2, e.clientY - r.y - r.height / 2)]; }</script>`;
const clicks = async what => {
  for (const name of ['A', 'B', 'C', 'A']) {
    await button(name).click();
    const [trusted, hit, off] = await web.evaluate(() => hit);
    if (!trusted || hit !== name || off > 2.5) {
      throw new Error(`${what}: the click on ${name} came to ${hit}, ${off} from its middle`);
    }
  }
};
const zoomed = async (view, what) => {
  await clicks(what);
  objc.send(view, 'setPageZoom:', 1.5);
  await clicks(`${what}, zoomed`);
  objc.send(view, 'setMagnification:centeredAtPoint:', 2, { x: 50, y: 50 });
  await clicks(`${what}, zoomed and magnified`);
};
first.load(places);
await button('C').waitFor({ state: 'attached' });
await zoomed(first.view, 'a page');
first.close();
const under = open({ style: 15 | 1 << 15 });
under.load(places);
await button('C').waitFor({ state: 'attached' });
await zoomed(under.view, 'a page below the title bar');
under.close();

// ---- frames, the mouse, and keys that the page listens to
const second = open();
second.load(`<title>More</title><style>body { margin: 0 } #box { position: absolute; left: 10px; top: 150px; width: 40px; height: 40px }</style>
  <p id=did>-</p><div role=button id=box aria-label=Box></div><div role=button aria-label=Goal style="position: absolute; left: 300px; top: 200px; width: 60px; height: 60px"></div>
  <iframe style="border: 5px solid; width: 200px; height: 60px" srcdoc="<body style='height: 900px'><button style='position: absolute; top: 600px' onclick='this.textContent = 1'>Framed</button>"></iframe>
  <iframe style="width: 90px; height: 60px" src="data:text/html,<button>Foreign</button>"></iframe>
  <p style="position: absolute; top: 3000px">End</p>
  <script>
    let held; box.onmouseenter = () => did.textContent = 'over'; box.onmouseleave = () => did.textContent = 'left';
    box.onmousedown = e => held = [e.clientX - box.offsetLeft, e.clientY - box.offsetTop]; onmouseup = () => held = null;
    onmousemove = e => { if (held) { box.style.left = e.clientX - held[0] + 'px'; box.style.top = e.clientY - held[1] + 'px'; } };
    onkeydown = e => did.textContent = e.key;
  </script>`);
await button('Framed').tap();
await expect(button('1')).toBeVisible();
await expect(button('Foreign')).toHaveCount(0);
await button('Box').hover();
await expect(page.getByText('over')).toBeVisible();
await button('Goal').hover();
await expect(page.getByText('left')).toBeVisible();
await page.getByText('left').tap();   // the keys go to the frame until then
await app.press('k');
await expect(get('text', 'k')).toBeVisible();
await button('Box').dragTo(button('Goal'));
expect(await web.evaluate(() => [box.offsetLeft, box.offsetTop])).toEqual([311 - 1, 211 - 1]);
await app.mouse.wheel(0, 400);
await expect(button('Box')).not.toBeVisible();
await app.scrollTo(page.getByText('End'));
await expect(page.getByText('End')).toBeVisible();

// ---- a page that hangs: each look waits a second for it, and the rest of the app goes on
await button('Box').tap();
await expect(button('Box')).toBeVisible();
objc.send(second.view, 'evaluateJavaScript:completionHandler:', 'for (const end = Date.now() + 8000; Date.now() < end;); 1', null);
const before = performance.now();
expect(await app.snapshot()).toMatch(/webView "More" \(the page doesn't answer\):/);
expect(performance.now() - before).toBeLessThan(3000);
await app.getByRole('textbox', { name: 'Note' }).fill('typed meanwhile', { timeout: 20000 });
await expect(app.getByRole('textbox', { name: 'Note' })).toHaveValue('typed meanwhile');
await expect.poll(() => app.snapshot(), { timeout: 20000 }).toMatch(/webView "More":/);

// ---- a page with nothing on it, and one without JavaScript
second.load('<title>Blank</title>');
await expect(page.getByText('Blank')).toHaveValue('there is nothing to read on the page');
second.close();
const configuration = make('WKWebViewConfiguration', 'init');
objc.send(objc.send(configuration, 'preferences'), 'setJavaScriptEnabled:', false);
const still = open({ configuration });
still.load('<title>Still</title><h1>Hello</h1><input aria-label=Name>');
await field('Name').fill('Ada');
await expect(field('Name')).toHaveValue('Ada');
await expect(get('heading', 'Hello')).toBeVisible();
await fails(() => web.title(), /Cannot execute JavaScript/);
still.close();
await expect(app.getByRole('webView')).toHaveCount(0);
