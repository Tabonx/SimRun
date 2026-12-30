# Pasteboard

`UIPasteboard` reads and writes the Mac's pasteboard: text, rich text, images and URLs. Named pasteboards are shared by the apps
and kept off the Mac's. A headless app has private ones.

## How UIKit talks to it

- Pasteboard.framework connects to `com.apple.pasteboard.pasted` with `PBClientToServerProtocol`.
- A `PBItemCollection` **carries no data**, only item UUIDs, types and metadata. Reading asks for one representation at a time.
  Saving passes a `dataProviderEndpoint` that the server pulls from.
- UIKit caches each collection and drops it only on the notification `com.apple.pasteboard.changed` `{state: n}`. If `state` is
  that of its own last save (`PBSaveResponse`), it takes the change for its own. iOS 27 added `removedItemUUIDs:` to that
  response's initializer.
- Without a server every save takes seconds and the pasteboard is empty. The real daemon needs TCC, FrontBoard, RunningBoard and
  SpringBoard.

## SkyRoom's version

The pboard module checks in the service in the app's namespace. It passes contents to the server over `com.tabonx.skyroom.pasteboard`,
which has the `NSPasteboard`.

- On a save it connects to the data provider before it replies, or the client may drop the provider and lose the copy. It pulls
  the data after the reply, because the client's main thread may be waiting while its provider needs that thread.
- `public.url` is a binary property list `[string, base]` on iOS and plain UTF-8 on the Mac.
- `UIPasteboardChangedNotification` fires only for the app's own changes, as on iOS. Others show as a new `changeCount`.
- The Mac has no notification for a changed pasteboard. SkyRoom looks when it becomes active, and every 0.5 s while it is.
- **Paste in the edit menu** counts a tap only if backboardd signed the touch, so it did nothing here.
  `-[_UIEditMenuContentPresentation wantsPasteTouchAuthenticationInEditMenuListView:]` → NO.

## Not supported

- `UIPasteControl`, and the prompt "Allow Paste". Paste in a `UIContextMenuInteraction` is untested.
- Pattern detection finds nothing.
- A process that exits within milliseconds of copying can lose that copy.
