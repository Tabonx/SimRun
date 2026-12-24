// check: app=Around
// The share sheet is iOS's own: what it shares, the system's activities and the app's (docs/system.md).
const share = async (what, activity) => {
  await app.getByRole("button", { name: what, exact: true }).tap();
  await app.getByRole("button", { name: activity, exact: true }).tap({ timeout: 30000 });
  await expect(app.getByRole("button", { name: activity, exact: true })).not.toBeVisible();
};
await app.getByRole("button", { name: "share", exact: true }).tap();
await expect(app.getByText("example.com")).toBeVisible({ timeout: 30000 });
await expect(app.getByRole("button", { name: "More", exact: true })).toBeVisible();
await app.waitForIdle();
await app.tap(200, 150);
await expect(app.getByText("example.com")).not.toBeVisible();
await share("share", "Copy");
expect(objc.send(objc.send("UIPasteboard", "generalPasteboard"), "string")).toBe("https://example.com/cake");
await share("share-image", "Order");
await share("share-image", "Save Image");
