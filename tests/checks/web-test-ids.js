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

// the `id` of a text is the text's, next to a test ID as well
await show(`<output id=guests data-testid=guest-count>2</output><div data-testid=result><p id=total>5 EUR</p></div>
  <p id=save>Saved</p><button data-testid=save>Save</button><div id=page><p>Loading</p></div><p id=around><button id=inside>Go</button></p>
  <p id=error style="visibility: hidden">Required <b id=why style="visibility: visible">Why?</b></p>`);
await expect(app.getByTestId('error')).toBeHidden();
await expect(app.getByText('Required')).toHaveCount(0);
await expect(app.getByTestId('why')).toBeVisible();
await web.evaluate(() => { document.getElementById('error').style.visibility = ''; });
await expect(app.getByText('Required')).toBeVisible();
for (const id of ['guests', 'guest-count']) {
  await expect(app.getByTestId(id)).toHaveText('2');
}
for (const id of ['result', 'total']) {
  await expect(app.getByTestId(id)).toHaveText('5 EUR');
}
await expect(app.getByTestId('save')).toHaveText('Saved');
for (const id of ['page', 'around']) {
  await expect(app.getByTestId(id)).toHaveCount(0);
}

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
