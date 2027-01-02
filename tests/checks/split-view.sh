#!/bin/zsh -f
# check: covers=src/sim/shims/app/script/ax.m,src/script/js/audit.js
# A split view has the elements of its columns only, not what UIKit puts between them to drag.
skyroom run --detach --headless --mute -p $PROFILE -d "iPad Pro 11-inch (M5)" $APPS/Hello.app || exit 1
skyroom eval Hello -p $PROFILE '
  const send = objc.send, make = name => send(send(name, "alloc"), "init");
  const split = send(send("UISplitViewController", "alloc"), "initWithStyle:", 1);
  for (const [column, title] of [[0, "Parts"], [2, "Part"]]) {
    const controller = make("UIViewController");
    send(controller, "setTitle:", title);
    send(split, "setViewController:forColumn:", controller, column);
  }
  send(split, "setPreferredDisplayMode:", 2);
  send(send(send("UIApplication", "sharedApplication"), "keyWindow"), "setRootViewController:", split);
  await expect(app.getByRole("heading", { name: "Parts" })).toBeVisible();
  await expect(app.getByRole("heading", { name: "Part", exact: true })).toBeVisible();
  await expect(app.getByRole("slider")).toHaveCount(0);
  expect(await app.audit()).toEqual([]);'
