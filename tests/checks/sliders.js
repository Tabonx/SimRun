// check: app=SUI args="-sliders" timeout=180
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
  for (const value of ['40', '9', '12.5', '50', '0', 25]) {
    await slider('Volume').fill(value);
    expect(Math.abs((await state())[0] - value)).toBeLessThan(0.5);
  }
  expect(await failure(() => slider('Volume').fill('80'))).toMatch(/can't be "80"\. The nearest it takes: 50$/);
  expect(await failure(() => slider('Volume').fill('loud'))).toMatch(/can't be "loud"\. It takes values such as /);
});

await step('a slider with steps', async () => {
  for (const value of [8, 2, 10, 0, 6]) {
    await slider('Level').fill(value);
    expect((await state())[1]).toBe(value);
  }
  expect(await failure(() => slider('Level').fill('3'))).toMatch(/can't be "3"\. The nearest it takes: 2 and 4$/);
});

await step('a UISlider, by its percentage', async () => {
  for (const [value, balance] of [['80 %', 60], ['25%', -50], ['100', 100], ['0', -100]]) {
    await slider('Balance').fill(value);
    expect(Math.abs((await state())[2] - balance)).toBeLessThan(1.5);
  }
});

await step('an adjustable element of the app\'s own', async () => {
  for (const [value, rating] of [['9', 9], ['4 of 10', 4], ['0', 0], ['10', 10]]) {
    await slider('Rating').fill(value);
    expect((await state())[3]).toBe(rating);
  }
  expect(await failure(() => slider('Rating').fill('12'))).toMatch(/slider "Rating" value="10 of 10" can't be "12"\. The nearest it takes: 10 of 10$/);
});

await step('a wheel', async () => {
  const wheel = app.getByRole('slider').last();
  for (const fruit of ['Cherry', 'Apple', 'Banana']) {
    await wheel.fill(fruit);
    await expect(app.getByTestId('values')).toHaveText(new RegExp(`${fruit}$`));
  }
  expect(await failure(() => wheel.fill('Plum'))).toMatch(/It takes values such as Banana, Cherry, Apple$/);
});

return 'all steps passed';
