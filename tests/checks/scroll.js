// check: app=SUI args="-feed YES" timeout=180
// scrollToEnd goes to the end as a finger would: every row of a lazy list appears, and what loads on the way is scrolled too.
if (!await app.scrollToEnd()) {
  throw new Error('the end was not reached');
}
await expect(app.getByText('Item 119', { exact: true })).toBeVisible();
await expect(app.getByText('Seen 120', { exact: true })).toBeVisible();

await app.getByText('Card 1', { exact: true }).scrollToEnd({ edge: 'right' });
await expect(app.getByText('Card 19', { exact: true })).toBeVisible();
await expect(app.getByText('Item 119', { exact: true })).toBeVisible();

await app.scrollToEnd({ edge: 'top' });
await expect(app.getByText('Item 0', { exact: true })).toBeVisible();

const error = await app.scrollToEnd({ edge: 'end' }).catch(e => e.message);
if (!/edge is "top"/.test(error)) {
  throw new Error(`an edge there is no such thing as: ${error}`);
}
return 'every row was seen';
