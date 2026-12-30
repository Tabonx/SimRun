#!/bin/zsh
# The share sheet (docs/system.md): what it lists and in which order, the app's activity, Copy, Save Image, Save to Files
# and closing it.
# check: timeout=180 slow
# check: covers=src/sim/shims/sharingd/,src/sim/shims/app/system/sharesheet.m,src/sim/shims/app/system/viewservices.m
fail() { print "$*"; exit 1; }
evaluate() { skyroom eval ShareTest -p $PROFILE "
  app.setDefaultTimeout(20000);
  const button = (name) => app.getByRole('button', { name, exact: true });
  const status = (text) => expect(app.getByTestId('status')).toHaveText(text);
  $1" || fail "$2"; }

skyroom run --detach --timeout 150 -p $PROFILE $APPS/ShareTest.app || fail "ShareTest doesn't launch"
evaluate '
await button("Link").tap();
await button("Copy").tap();
await expect(button("Copy")).toBeHidden();
const copied = () => String(objc.send(objc.send(objc.send("UIPasteboard", "generalPasteboard"), "URL"), "description"));
for (let i = 0; i < 100 && copied() !== "https://example.com/article"; i++) await sleep(100);
if (copied() !== "https://example.com/article") throw new Error(`copied ${copied()}`);' "a ShareLink isn't copied"
evaluate '
await button("Text").tap();
await button("Copy").tap();
await status("com.apple.UIKit.activity.CopyToPasteboard completed");
await button("Text").tap();
await button("Stamp").tap();
await status("com.tabonx.skyroom.stamp completed");' "an activity of the sheet doesn't reach the app"
evaluate '
await button("Toolbar").tap();
const link = (await app.getByText("example.com").first().info()).frame.y;
if (link < 62 || link > 150) throw new Error(`the sheet of a toolbar button is not right below the status bar, its header at ${link}`);
await button("Copy").tap();
await expect(button("Copy")).toBeHidden();' "the sheet of a toolbar button is misplaced"
evaluate '
await button("Link").tap();
await expect(app.getByText("example.com")).toBeVisible();
await expect(button("More")).toBeVisible();
await app.waitForIdle();
await app.tap(200, 150);
await expect(app.getByText("example.com")).toBeHidden();
await button("Image").tap();
await button("Save Image").tap();
await status("com.apple.UIKit.activity.SaveToCameraRoll completed");' "the sheet has no apps, stays open, or saves no picture"
evaluate '
await button("Image").tap();
await button("View More").tap();
const listed = (await app.snapshot()).match(/(?<=button ").*(?=" #actionGroupCell)/g).join();
if (listed !== "Copy,Stamp,Save Image,View Less,Assign to Contact,Print,Save to Files") throw new Error(`lists ${listed}`);
const top = (await button("Close").info()).frame.y;
await expect(button("Save to Files")).toBeVisible();
if (top < 62 || top > 100) throw new Error(`the sheet is not right below the status bar, its Close button at ${top}`);
await button("Close").tap();
await status("none cancelled");
await button("Image").tap();
await button("View More").tap();
await button("Stamp").tap();
await status("com.tabonx.skyroom.stamp completed");
await button("Without Copy").tap();
await expect(button("Stamp")).toBeVisible();
await expect(button("Copy")).toHaveCount(0);' "the sheet doesn't close, or lists an excluded activity"
skyroom quit ShareTest -p $PROFILE

skyroom run --detach --timeout 150 -p $PROFILE $APPS/ShareTest.app || fail "ShareTest doesn't launch again"
evaluate 'await button("File").tap(); await button("Save to Files").tap();' "a file can't be saved"
skyroom pick ShareTest -p $PROFILE --cancel || fail "saving can't be cancelled"
evaluate '
await expect(button("Copy")).toBeVisible();
await button("Save to Files").tap();' "the sheet doesn't come back after a cancelled save"
mkdir $TMP/saved
skyroom pick ShareTest -p $PROFILE $TMP/saved || fail "a file can't be saved to a folder of the Mac"
evaluate 'await status("com.apple.DocumentManagerUICore.SaveToFiles completed");' "a finished save doesn't reach the app"
[[ $(<$TMP/saved/Report.txt) == numbers ]] || fail "the saved file isn't in the folder"
skyroom quit ShareTest -p $PROFILE
