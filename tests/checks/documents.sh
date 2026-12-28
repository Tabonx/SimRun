#!/bin/zsh
# The document browser (docs/docpicker.md): documents made, opened, renamed and picked from the Mac.
# check: timeout=180
# check: covers=src/sim/shims/app/docpicker/,src/host/simrund/sim2host/docpickerhost,include/docpicker.h
# check: covers=src/sim/common/types.m,src/host/simrund/server/screen.m
fail() { print "$*"; exit 1; }
evaluate() { simrun eval DocTest -p $PROFILE "app.setDefaultTimeout(20000); $1" || fail "$2"; }

print "a note of the Mac" > $TMP/Mac.note
simrun run --detach -p $PROFILE $APPS/DocTest.app || fail "DocumentGroup doesn't launch"
evaluate '
await expect(app.getByText("photo.png")).toBeDisabled();
await app.getByText("Folder").tap();
await app.getByText("Old.note").tap();
await expect(app.getByTestId("Text")).toHaveValue("an old note");
await app.getByTestId("Text").tap();
await expect(app.getByTestId("Text")).toBeFocused();' "a document of a DocumentGroup doesn't open"
simrun quit DocTest -p $PROFILE

simrun run --detach -p $PROFILE $APPS/DocTest.app || fail "DocumentGroup doesn't launch again"
evaluate '
await app.getByRole("button", { name: "Create Document" }).last().tap();
await app.getByTestId("Text").fill("typed");
await app.getByRole("button", { name: "Back" }).first().tap();
await app.getByText(/^Untitled.*note$/).tap();
await expect(app.getByTestId("Text")).toHaveValue("typed");' "a new document of a DocumentGroup isn't kept"
simrun quit DocTest -p $PROFILE

BROWSER=uikit simrun run --detach -p $PROFILE $APPS/DocTest.app || fail "UIDocumentBrowserViewController doesn't launch"
evaluate '
await app.getByRole("button", { name: "Create Document" }).tap();
await expect(app.getByTestId("Status")).toHaveText(/^created Untitled/);
await app.getByRole("button", { name: "Untitled.note" }).tap();
await expect(app.getByRole("button", { name: "Close Renamed.note" })).toBeVisible();
await app.getByRole("button", { name: "Close Renamed.note" }).tap();
await expect(app.getByRole("button", { name: "Renamed.note" })).toBeVisible();
await app.getByRole("button", { name: "Browse" }).tap();' "a UIDocumentBrowserViewController doesn't make, rename and open a document"
simrun pick DocTest -p $PROFILE $TMP/Mac.note || fail "a document of the Mac can't be picked"
evaluate 'await expect(app.getByRole("button", { name: "Close Renamed.note" })).toBeVisible();' "the picked document doesn't reach the app"
[[ -f $TMP/Renamed.note ]] || fail "the Mac's document wasn't renamed where it is"
simrun quit DocTest -p $PROFILE

# a file saved in place of itself, in a folder that has two paths
PICKERTEST=export simrun run --detach -p $PROFILE $APPS/PickerTest.app || fail "PickerTest doesn't launch"
from=$(simrun eval PickerTest -p $PROFILE 'objc.send(objc.send(objc.send("NSFileManager", "defaultManager"), "temporaryDirectory"), "path")')
ln -s $from $TMP/other
simrun pick PickerTest -p $PROFILE "$TMP/other/PickerTest export.txt" || fail "the export can't be answered"
[[ -s "$from/PickerTest export.txt" ]] || fail "a file saved in place of itself is gone"
simrun quit PickerTest -p $PROFILE
