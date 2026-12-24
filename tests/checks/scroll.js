// check: app=HIDTest
// app.scrollTo in a table of 100 rows, whose far ones don't exist yet.
const row = n => app.getByText(`Row ${n}`, { exact: true });
await app.scrollTo(row(40));
await expect(row(40)).toBeVisible();
await app.scrollTo('bottom');
await expect(row(99)).toBeVisible();
const message = await app.scrollTo(row(5)).then(() => 'none', e => e.message);
expect(message).toContain("isn't on the way down");
return 'all steps passed';
