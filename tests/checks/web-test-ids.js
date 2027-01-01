// check: app=WebTest
// check: covers=src/script/js/webpage.js,src/sim/shims/app/script/axweb.m,src/script/web.m
// `getByTestId` on a web page finds the test IDs of web frameworks, also of an element around what is listed.
await web.waitFor('h1');
const show = html => web.evaluate(html => { document.body.innerHTML = html; }, html);
await show(`<button id=dom data-testid=save>Save</button><button id=plain>Plain</button><input data-test-id=name aria-label=Name>
  <p data-testid=total>5 EUR</p><div data-testid=wrapped><button id=own>Wrapped</button></div><div data-testid=outer><span data-testid=inner>Inside</span></div>
  <div data-test-id=email><label for=field>Email</label><input id=field><p>Required</p></div>`);
await expect(app.getByTestId('save')).toHaveText('Save');
await expect(app.getByTestId('plain')).toHaveText('Plain');
await expect(app.getByTestId('total')).toHaveText('5 EUR');
await expect(app.getByTestId('wrapped')).toHaveText('Wrapped');
for (const id of ['dom', 'own', 'field']) {
  await expect(app.getByTestId(id)).toHaveCount(1);
}
await expect(app.getByTestId('inner')).toHaveText('Inside');
await expect(app.getByTestId('outer')).toHaveCount(0);
await app.getByTestId('name').fill('Ann');
await app.getByTestId('email').fill('ann@example.com');
await expect(app.getByTestId('email')).toHaveValue('ann@example.com');

// an `id` comes before the same test ID
await show('<label data-testid=name for=name>Name</label><input id=name><button data-testid=save>Publish</button><button id=save>Save</button>');
await app.getByTestId('name').fill('Ann');
await expect(app.getByTestId(/^save$/)).toHaveText('Save');

// what has more in it keeps its ID to itself
await show(`<main data-testid=page><h2>Find</h2><input id=query aria-label=Query><button>Go</button></main>
  <p data-testid=terms>I agree to the <span onclick="document.title = 'terms'">terms</span></p>`);
for (const id of ['page', 'terms']) {
  await expect(app.getByTestId(id)).toHaveCount(0);
}
await app.getByTestId('query').fill('Ann');
await app.getByText('terms', { exact: true }).tap();
await expect.poll(() => web.title()).toBe('terms');

// a text in several nodes is one, and a tap looks at all of it
await show('<p onclick="document.title = \'count\'" style="display: inline-block" data-testid=count>Count: </p>');
await web.evaluate(() => { document.querySelector('p').append(document.createComment('!'), '3', ' of 7'); });
await expect(app.getByTestId('count')).toHaveText('Count: 3 of 7');
await expect(app.getByText('Count')).toHaveCount(1);
await app.getByTestId('count').tap();
await expect.poll(() => web.title()).toBe('count');
await web.evaluate(() => { document.body.insertAdjacentHTML('beforeend', '<i style="position: fixed; inset: 0; background: red"></i>'); });
await app.getByText('Count').tap({ timeout: 300 }).then(() => { throw new Error('the cover is no obstacle'); }, e => expect(String(e)).toContain('covered'));
