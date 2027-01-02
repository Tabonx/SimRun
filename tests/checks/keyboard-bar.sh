#!/bin/zsh -f
# check: covers=src/sim/shims/app/script/axtap.m,src/script/js/audit.js
# An iPad's on-screen keyboard has a bar with iOS's suggestions and the app's own buttons: the audit judges only those of the app.
skyroom run --detach --headless --mute -p $PROFILE -d "iPad Pro 11-inch (M5)" $APPS/KeyboardTest.app || exit 1
skyroom eval KeyboardTest -p $PROFILE '
  const send = objc.send, make = name => send(name, "alloc");
  const button = send("UIButton", "buttonWithType:", 5), own = send(make("UIBarButtonItem"), "initWithCustomView:", button);
  send(button, "setAccessibilityLabel:", "");
  send(button, "setAccessibilityIdentifier:", "own");
  await app.set({ keyboard: "software" });
  await app.getByTestId("plain").tap();
  const field = send(send(send("UIApplication", "sharedApplication"), "keyWindow"), "firstResponder");
  const groups = [send(make("UIBarButtonItemGroup"), "initWithBarButtonItems:representativeItem:", [own], null)];
  send(send(field, "inputAssistantItem"), "setLeadingBarButtonGroups:", groups);
  send(field, "reloadInputViews");
  await expect(app.getByTestId("own")).toBeVisible();
  expect(await app.audit()).toEqual(["app.getByTestId(\"own\") has no name for VoiceOver".replaceAll("\"", "\x27")]);'
