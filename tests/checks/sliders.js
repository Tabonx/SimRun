// check: app=SUI args="-sliders" timeout=180
// check: covers=src/sim/shims/app/script/js/slider.js,src/sim/shims/app/script/axtap.m
// sliders.js — fill() on everything adjustable: SwiftUI's sliders, a UISlider, a rating of the app's own, a wheel.

const step = async (name, f) => {
  const t = Date.now();
  await f();
  console.log(`ok  ${name} (${Date.now() - t} ms)`);
};
const slider = name => app.getByRole('slider', { name });
const failure = async f => {
  try {
    await f();
  } catch (e) {
    return String(e);
  }
  throw new Error('expected an error');
};
// what the app itself has got: volume, level, balance, rating, fruit
const state = async () => (await app.getByTestId('values').text()).split(' ').map(v => Number.isNaN(parseFloat(v)) ? v : parseFloat(v.replace(',', '.')));

await step('a continuous slider, up, down and to its ends', async () => {
  for (const value of ['40', '12.5', '0', '2', 25]) {
    await slider('Volume').fill(value);
    expect(Math.abs((await state())[0] - value)).toBeLessThan(0.5);
  }
  expect(await failure(() => slider('Volume').fill('80'))).toMatch(/can't be "80"\. The nearest it takes: 50$/);
  expect(await failure(() => slider('Volume').fill('loud'))).toMatch(/can't be "loud"\. It takes values such as /);
});

await step('a day before the one shown', async () => {
  await slider('Day').fill('December 1, 2026', { timeout: 3000 });
  await expect(app.getByTestId('day')).toHaveText('1');
});

await step('digits that are no number, as text', async () => {
  for (const [value, inches] of [["5'10", '10'], ["5'9", '9'], ['5’11', '11']]) {
    await slider('Height').fill(value);
    await expect(app.getByTestId('inches')).toHaveText(inches);
  }
  for (const value of ["5'1", '5']) {
    expect(await failure(() => slider('Height').fill(value))).toContain(`can't be "${value}". It takes values such as `);
  }
});

await step('a slider with steps', async () => {
  for (const value of [10, 0, 2, 6]) {
    await slider('Level').fill(value);
    expect((await state())[1]).toBe(value);
  }
  expect(await failure(() => slider('Level').fill('3'))).toMatch(/can't be "3"\. The nearest it takes: 2 and 4$/);
});

await step('an adjustable element of the app\'s own', async () => {
  for (const [value, rating] of [['9', 9], ['4 of 10', 4], ['0', 0], ['10', 10]]) {
    await slider('Rating').fill(value);
    expect((await state())[3]).toBe(rating);
  }
  expect(await failure(() => slider('Rating').fill('12'))).toMatch(/slider "Rating" value="10 of 10" can't be "12"\. The nearest it takes: 10 of 10$/);
});

await step('no longer than the timeout', async () => {
  expect(await failure(() => slider('Year').fill('99999', { timeout: 1000 }))).toMatch(/slider "Year" value="2\D?\d+ AD" isn't "99999" after 1000 ms/);
});

await step('a UISlider, by its percentage', async () => {
  for (const [value, balance] of [['80 %', 60], ['25%', -50], ['100', 100], ['97', 94], ['0', -100], ['2', -96], ['4', -92]]) {
    await slider('Balance').fill(value);
    expect(Math.abs((await state())[2] - balance)).toBeLessThan(1.5);
  }
  await slider('Balance').fill('80 %');
  const before = (await state())[2];
  for (const value of ['', ' ', 'loud']) {
    expect(await failure(() => slider('Balance').fill(value))).toContain(`can't be ${JSON.stringify(value)}. It takes values such as `);
  }
  expect((await state())[2]).toBe(before);
});

await step('a UISlider whose value falls while it rises', async () => {
  for (const value of ['60', '20 left', '90', '100', '99', '97']) {
    await slider('Remaining').fill(value);
    expect(Math.abs(parseFloat((await slider('Remaining').info()).value) - parseFloat(value))).toBe(0);
  }
});

await step('a wheel', async () => {
  const wheel = app.getByRole('slider').last();
  for (const fruit of ['Cherry', 'Apple', 'Banana']) {
    await wheel.fill(fruit);
    await expect(app.getByTestId('values')).toHaveText(new RegExp(`${fruit}$`));
  }
  await app.getByRole('slider').filter({ hasText: 'Banana' }).fill('Cherry');
  await expect(app.getByTestId('values')).toHaveText(/Cherry$/);
  await wheel.fill('Banana');
  expect(await failure(() => wheel.fill('Plum'))).toMatch(/It takes values such as Banana, Cherry, Apple$/);
});

return 'all steps passed';
