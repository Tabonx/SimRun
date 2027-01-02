"""Signing in on the web (ASWebAuthenticationSession) against a server here, SFSafariViewController, and scripts' `web`."""
import json
import plistlib
import socket
import struct
import unittest

import oauth
from system import AppTest, skyroom

CANCELLED = "signed in: no, com.apple.AuthenticationServices.WebAuthenticationSession 1"


class Web(AppTest):
    @classmethod
    def setUpClass(cls):
        cls.server = oauth.serve()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        self.launch(arguments=["-url", f"http://localhost:{self.server.server_port}/authorize?state=xyz"])

    def sign_in(self, name):
        self.eval(f"""await app.getByRole('textbox', {{ name: 'Name' }}).fill({name!r});
                      await app.getByRole('button', {{ name: 'Allow', exact: true }}).tap()""")
        self.wait(f"signed in: systemtest-auth://callback?code=code-for-{name}&state=xyz")

    def test_sign_in(self):
        self.tap("Sign in on the web")
        alert = self.eval("await app.getByRole('button', { name: 'Continue' }).waitFor(); return app.snapshot()")
        self.assertIn("“SystemTest” Wants to Use “localhost” to Sign In", alert)
        self.tap("Continue")
        page = self.eval("await app.getByRole('heading', { name: 'Who are you?' }).waitFor(); return app.snapshot()")
        self.assertRegex(page, r'(?s)textbox "Name".*button "Allow"')
        self.sign_in("joe")
        # Safari's cookies: another session knows the user, a private one doesn't
        self.tap("Sign in on the web")
        self.tap("Continue")
        self.assertEqual(self.eval("web.text('h1')"), "Welcome back, joe")
        self.tap("Cancel")
        self.wait(CANCELLED)
        self.tap("Sign in privately")
        self.assertEqual(self.eval("web.text('h1')"), "Who are you?")
        self.sign_in("ann")

    def test_declined(self):
        self.tap("Sign in on the web")
        self.tap("Cancel")
        self.wait(CANCELLED)

    def test_a_tap_waits_for_the_alert(self):
        # UIKit drops the touches of an alert that is still coming, whose buttons don't move
        self.eval("""const first = app.getByRole('button', { name: 'Sign in on the web' }).tap();
                     await app.getByRole('button', { name: 'Cancel' }).tap(); await first""")
        self.wait(CANCELLED)

    def test_safari(self):
        self.tap("Show a web page")
        self.wait("page loaded: true")
        self.assertEqual(self.eval("web.title()"), "Sign in")
        self.assertEqual(self.eval("web.evaluate(n => document.querySelectorAll('input').length + n, 40)"), "42")
        self.assertEqual(self.eval("""await app.getByRole('textbox', { name: 'Name' }).fill('joe');
                                      return web.evaluate("document.querySelector('[name=user]').value")"""), "joe")
        self.tap("Close")
        self.wait("page closed")
        done = skyroom("eval", self.app, "web.text('h1', { timeout: 300 })")
        self.assertEqual((done.returncode, "no web view is on the screen" in done.stderr), (1, True), done.stderr)


class Page(AppTest):
    """scripts on a page in a WKWebView: `app`'s locators and `web`"""
    app = "WebTest"

    def show(self, body, script):
        """what `script` returns with `body` on the page, whose buttons say in `document.title` that they were hit"""
        if self.share():   # with a web view of its own
            self.eval("""objc.send(objc.send(objc.send("UIApplication", "sharedApplication"), "keyWindow"), "setRootViewController:",
                                   objc.send(objc.send("VC", "alloc"), "init"))""")
        return self.eval(f"""await web.waitFor('h1');
            await web.evaluate(html => {{
              document.body.innerHTML = html; document.title = '';
              addEventListener('click', e => {{ document.title += e.target.id + ','; }}, true);
            }}, {body!r});
            const button = name => app.getByRole('button', {{ name, exact: true }});
            const hits = async () => {{ await sleep(500); return web.title(); }};
            {script}""")

    def test_fill_replaces(self):
        values = self.show("<input aria-label=Name value=old><textarea aria-label=Bio>old</textarea><div contenteditable aria-label=Note>old</div>", """
            for (const name of ['Name', 'Bio', 'Note']) { await app.getByRole('textbox', { name }).fill('new'); }
            await app.getByRole('textbox', { name: 'Bio' }).fill('');
            return web.evaluate(() => [...document.body.children].map(e => e.value ?? e.textContent).join())""")
        self.assertEqual(values, "new,,new")

    def test_names_through_slots_and_shadows(self):
        parts = {"button": "<button><span hidden>Busy</span><i style='visibility: hidden'><slot name=tip></slot></i><slot name=icon></slot><slot>Default</slot></button>", "nested": "<my-button><slot></slot></my-button>",
                 "link": "<a href='#a'><slot></slot></a>", "field": "<label style='display: block'><slot></slot><input></label>", "heading": "<h2><slot></slot></h2>",
                 "word": "<b>in a shadow</b>", "drawing": "<svg width=9 height=9><slot></slot></svg>"}
        body = """<my-button>Save<br>all<b slot=tip>Tip</b></my-button> <my-button></my-button> <my-button><i slot=icon>!</i>Del<em>ete</em></my-button>
            <my-button><img alt=Close width=9 height=9></my-button> <my-nested>Nested</my-nested> <my-link>More</my-link> <my-field>Email</my-field>
            <my-heading>Title</my-heading> <my-heading><a href="#b">Linked</a></my-heading> <button><div>Row</div><my-word></my-word></button>
            <label style="display: block"><select style="display: block"><option>Small<option>Large</select>Size</label>
            <label for=hidden hidden>Search</label><input id=hidden> <my-drawing></my-drawing>"""
        found = self.show(body, f"""await web.evaluate(parts => {{
              for (const [name, html] of Object.entries(parts)) {{
                customElements.define(`my-${{name}}`, class extends HTMLElement {{
                  constructor() {{ super(); this.attachShadow({{ mode: 'open' }}).innerHTML = html; }}
                }});
              }}
            }}, {json.dumps(parts)});
            const names = [];
            for (const role of ['button', 'combobox', 'link', 'textbox', 'heading']) {{
              for (const e of await app.getByRole('webView').getByRole(role).all()) {{ names.push(`${{role}} ${{(await e.info()).name}}`); }}
            }}
            return names.join()""")
        self.assertEqual(found, "button Save all,button Default,button !Delete,button Close,button Nested,button Row in a shadow,combobox Size,link More,link Linked,textbox Email,textbox Search,heading Title")

    def test_names_from_labels(self):
        for expected, html in (("button Save changes", "<label for=x>Save changes</label><button id=x>Save</button>"),
                               ("button Go to Google", "<label for=x>Go to Google</label><button id=x>Go</button>"),
                               ("button Save changes", "<label>Save changes <button id=x>Save</button></label>"),
                               ("button for all", "<label><button id=x>Save</button> for <b>all</b></label>"),
                               ("button Save", "<label><button id=x>Save</button></label>"),
                               ("combobox Country of origin", "<label for=x>Country of origin</label><select id=x><option>Country</select>"),
                               ("combobox Country of origin", "<label>Country of origin <select id=x><option>Country</select></label>"),
                               ("textbox EMAIL", "<label style='text-transform: uppercase'>Email <input id=x></label>")):
            with self.subTest(html):
                self.assertEqual(self.show(html, "const { role, name } = await app.getByTestId('x').info(); return `${role} ${name}`"), expected)

    def test_fill_right_after_another_field(self):
        problems = self.show("<input aria-label=Name><textarea aria-label=Bio></textarea><div contenteditable aria-label=Note>old</div>", """
            const field = name => app.getByRole('textbox', { name }), problems = [];
            await field('Note').fill('first');
            for (let after = 100; after <= 350; after += 80) {
              await field('Name').tap(); await sleep(500);
              const tapped = field('Bio').tap();
              await sleep(after);
              await field('Note').fill('new').catch(e => problems.push(`${after}: ${e.message}`));
              await tapped;
            }
            return problems.join()""")
        self.assertEqual(problems, "")

    def test_fill_while_the_app_is_blocked(self):
        # the first keyboard blocks the main thread for longer than the timeout on a busy Mac
        problems = self.show("<input aria-label=Name>", """
            const field = app.getByRole('textbox', { name: 'Name' }), problems = [];
            await field.fill('first');
            for (let after = 35; after <= 350; after += 63) {
              objc.send(objc.send(objc.send("UIApplication", "sharedApplication"), "keyWindow"), "endEditing:", true);
              while ((await field.info()).focused) { await sleep(20); }
              const blocked = new Promise(done => setTimeout(() => done(objc.send("NSThread", "sleepForTimeInterval:", 0.7)), after));
              await field.fill('new', { timeout: 500 }).catch(e => problems.push(`${after}: ${e.message}`));
              await blocked;
            }
            return problems.join()""")
        self.assertEqual(problems, "")

    def test_field_is_focused_only_with_the_keyboard(self):
        focused = self.show("<input aria-label=Name>", """
            const field = app.getByRole('textbox', { name: 'Name' });
            await field.tap(); await sleep(500);
            const before = (await field.info()).focused;
            objc.send(objc.send(objc.send("UIApplication", "sharedApplication"), "keyWindow"), "endEditing:", true);
            await sleep(500);
            return `${before} ${(await field.info()).focused} ${await web.evaluate('document.hasFocus()')}`""")
        self.assertEqual(focused, "true false false")

    def test_tap_goes_to_what_is_behind_a_page_that_takes_no_touches(self):
        for off in "scrollView", "_currentContentView":
            with self.subTest(off):
                left = self.show("<p>Terms</p>", f"""
                    const window = objc.send(objc.send("UIApplication", "sharedApplication"), "keyWindow");
                    const card = objc.send(objc.send(window, "rootViewController"), "view");
                    const page = objc.send(objc.send(card, "subviews"), "firstObject");
                    objc.send(objc.send(page, "{off}"), "setUserInteractionEnabled:", false);
                    const tap = objc.send(objc.send("UITapGestureRecognizer", "alloc"), "initWithTarget:action:", page, "removeFromSuperview");
                    objc.send(card, "addGestureRecognizer:", tap);
                    await app.getByText("Terms").tap({{ timeout: 1500 }});
                    return app.getByText("Terms").count()""")
                self.assertEqual(left, "0")

    def test_activate(self):
        self.assertEqual(self.show("<button id=one>One</button>", "await button('One').activate(); return hits()"), "one,")

    def test_scroller_cuts_off(self):
        rows = "".join(f"<p><button id=b{n}>Row {n}</button></p>" for n in range(30))
        seen = self.show(f"<div style='height:150px;overflow:auto'>{rows}</div><button id=after>After</button>", """
            const seen = [(await button('Row 0').info()).visible, (await button('Row 9').info()).visible];
            await button('Row 20').tap(); await button('After').tap();
            return `${seen} ${await hits()}`""")
        self.assertEqual(seen, "true,false b20,after,")

    def test_tap_scrolls_and_follows_the_zoom(self):
        far = "<style>html { scroll-behavior: smooth }</style><input id=small aria-label=Small style='font-size:10px'><div style='height:3000px'></div>"
        self.assertEqual(self.show(far + "<p><button id=far>Far</button></p>", """
            await button('Far').tap();
            await app.getByRole('textbox', { name: 'Small' }).tap(); await sleep(1000);   // iOS zooms in to it
            await button('Far').tap();
            return hits()"""), "far,small,far,")

    def test_covered(self):
        problems = self.show("""<div style="height: 1500px"></div><button id=go>Go</button><div style="height: 1500px"></div><input id=code aria-label=Code value=42 readonly>
            <div id=wall style="position: fixed; inset: 0"><p>We use cookies</p><button id=accept>Accept</button></div>""", """
            const problem = done => done.then(() => 'none', e => e.message.replace(/^.*?: e\\d+ /, '').replace(/ \\(scrolling.*/, ''));
            const covered = await problem(button('Go').tap({ timeout: 800 }));
            await button('Accept').tap();
            await web.evaluate(() => { wall.style.bottom = 'auto'; scrollTo(0, go.offsetTop - 20); });
            await button('Go').tap();
            await web.evaluate(() => { wall.style.pointerEvents = 'none'; scrollTo(0, go.offsetTop - 20); });
            await button('Go').tap();
            return [covered, await problem(app.getByRole('textbox', { name: 'Code' }).fill('1', { timeout: 800 })), await hits()].join('\\n')""")
        self.assertRegex(problems, r'''^button "Go" #go is covered by <div#wall> with e\d+ button "Accept" #accept, app.getByTestId\('accept'\)
textbox "Code" value="42" #code is read-only
accept,go,go,code,$''')

    def test_ref_stays_with_its_node(self):
        kept = self.show("<button>Delete</button><button id=go>Go on</button>", """
            const refs = async () => Promise.all((await app.getByRole('button').all()).map(async b => (await b.info()).ref));
            const old = await refs();
            await web.evaluate(() => { document.body.style.display = 'none'; });
            await expect(app.getByRole('button')).toHaveCount(0);
            await web.evaluate(() => { document.body.style.display = ''; });
            const again = await refs();
            await web.evaluate(() => { document.body.innerHTML = '<button>Delete</button><button id=go>Delete account</button>'; });
            await button('Delete account').waitFor();
            return [old.join() === again.join(), (await refs()).filter(ref => old.includes(ref)).length].join()""")
        self.assertEqual(kept, "true,0")

    def test_an_option_is_chosen_in_the_menu(self):
        self.assertEqual(self.show("<select><option value=a>Apple<option value=b>Banana</select>", """
            const list = app.getByRole('combobox');
            await expect(list).toHaveValue('Apple');
            await list.tap();
            await button('Banana').tap();
            await expect(list).toHaveValue('Banana');
            return web.evaluate("document.querySelector('select').value")"""), "b")


class WebInspector(AppTest):
    app = "WebTest"

    def apps(self, path, name):
        """what a client is told when it connects, as ios_webkit_debug_proxy does"""
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(10)
            client.connect(path)
            message = plistlib.dumps({"__selector": "_rpc_reportIdentifier:", "__argument": {"WIRConnectionIdentifierKey": name}},
                                     fmt=plistlib.FMT_BINARY)
            client.sendall(struct.pack(">I", len(message)) + message)
            with client.makefile("rb") as stream:
                while True:
                    reply = plistlib.loads(stream.read(struct.unpack(">I", stream.read(4))[0]))
                    apps = reply["__argument"].get("WIRApplicationDictionaryKey")
                    if apps:
                        return [app["WIRApplicationBundleIdentifierKey"] for app in apps.values()]

    def test_lists_the_app_to_each_client(self):
        self.launch()
        self.eval("await web.waitFor('body')")
        path = self.do("webinspector").strip()
        for client in range(3):   # the daemon would end with the first
            self.assertIn("process-WebTest", self.apps(path, f"client {client}"))

    def test_needs_a_running_app(self):
        skyroom("quit", self.app)
        self.do("webinspector", status=6)


if __name__ == "__main__":
    unittest.main()
