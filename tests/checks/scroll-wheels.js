// check: app=SUI args="-wheels" timeout=180
// check: covers=src/script/js/core.js,src/sim/shims/app/script/ui.m
// app.scrollTo and app.scrollToEnd pass the wheel of a picker in a form, wherever it is, and don't turn it.
const chosen = app.getByTestId('chosen');
for (const dates of [false, true]) {
  for (const rows of [5, 6, 7, 9, 12]) {
    objc.send('WheelPage', 'show:rows:', dates, rows);
    await app.waitForIdle();
    await app.scrollTo(app.getByText(`After ${rows}`, { exact: true }), { timeout: 10000 });
    await app.scrollTo(chosen, { edge: 'top', timeout: 10000 });
    await app.scrollToEnd();
    await app.scrollToEnd({ edge: 'top' });
    await expect(chosen).toHaveText('3 1000000000');
  }
}
