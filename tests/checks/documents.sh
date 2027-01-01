#!/bin/zsh
# The document browser (docs/docpicker.md): documents made, opened, renamed and picked from the Mac.
# check: timeout=180
# check: covers=src/sim/shims/app/docpicker/,src/host/skyroomd/sim2host/docpickerhost,include/docpicker.h
# check: covers=src/sim/common/types.m,src/host/skyroomd/server/screen.m
fail() { print "$*"; exit 1; }
evaluate() { skyroom eval DocTest -p $PROFILE "app.setDefaultTimeout(20000); $1" || fail "$2"; }

print "a note of the Mac" > $TMP/Mac.note
skyroom run --detach -p $PROFILE $APPS/DocTest.app || fail "DocumentGroup doesn't launch"
evaluate '
await expect(app.getByText("photo.png")).toBeDisabled();
await app.getByText("Folder").tap();
await app.getByText("Old.note").tap();
await expect(app.getByTestId("Text")).toHaveValue("an old note");
await app.getByTestId("Text").tap();
await expect(app.getByTestId("Text")).toBeFocused();' "a document of a DocumentGroup doesn't open"
skyroom quit DocTest -p $PROFILE

skyroom run --detach -p $PROFILE $APPS/DocTest.app || fail "DocumentGroup doesn't launch again"
evaluate '
await app.getByRole("button", { name: "Create Document" }).last().tap();
await app.getByTestId("Text").fill("typed");
await app.getByRole("button", { name: "Back" }).first().tap();
await app.getByText(/^Untitled.*note$/).tap();
await expect(app.getByTestId("Text")).toHaveValue("typed");' "a new document of a DocumentGroup isn't kept"
skyroom quit DocTest -p $PROFILE

BROWSER=uikit skyroom run --detach -p $PROFILE $APPS/DocTest.app || fail "UIDocumentBrowserViewController doesn't launch"
evaluate '
await app.getByRole("button", { name: "Create Document" }).tap();
await expect(app.getByTestId("Status")).toHaveText(/^created Untitled/);
await app.getByRole("button", { name: "Untitled.note" }).tap();
await expect(app.getByRole("button", { name: "Close Renamed.note" })).toBeVisible();
await app.getByRole("button", { name: "Close Renamed.note" }).tap();
await expect(app.getByRole("button", { name: "Renamed.note" })).toBeVisible();
await app.getByRole("button", { name: "Browse" }).tap();' "a UIDocumentBrowserViewController doesn't make, rename and open a document"
skyroom pick DocTest -p $PROFILE $TMP/Mac.note || fail "a document of the Mac can't be picked"
evaluate 'await expect(app.getByRole("button", { name: "Close Renamed.note" })).toBeVisible();' "the picked document doesn't reach the app"
[[ -f $TMP/Renamed.note ]] || fail "the Mac's document wasn't renamed where it is"
skyroom quit DocTest -p $PROFILE

# a file saved in place of itself, in a folder that has two paths
PICKERTEST=export skyroom run --detach -p $PROFILE $APPS/PickerTest.app || fail "PickerTest doesn't launch"
from=$(skyroom eval PickerTest -p $PROFILE 'objc.send(objc.send(objc.send("NSFileManager", "defaultManager"), "temporaryDirectory"), "path")')
ln -s $from $TMP/other
skyroom pick PickerTest -p $PROFILE "$TMP/other/PickerTest export.txt" || fail "the export can't be answered"
[[ -s "$from/PickerTest export.txt" ]] || fail "a file saved in place of itself is gone"
skyroom quit PickerTest -p $PROFILE

# types that only the extension tells
touch $TMP/a.foozz $TMP/a.other $TMP/a.mp4
PICKERTEST=open skyroom run --detach -p $PROFILE $APPS/PickerTest.app || fail "PickerTest doesn't launch again"
skyroom pick PickerTest -p $PROFILE $TMP/a.other 2> /dev/null && fail "a picker takes a file of another type"
skyroom pick PickerTest -p $PROFILE $TMP/a.mp4 2> /dev/null && fail "a picker for audio takes a video"
skyroom pick PickerTest -p $PROFILE $TMP/a.foozz || fail "a picker refuses a file of a type that nobody declares"
skyroom quit PickerTest -p $PROFILE
