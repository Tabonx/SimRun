# Pasteboard

`UIPasteboard` reads and writes the Mac's pasteboard: text, rich text, images and URLs. Named pasteboards are shared by the apps
with a window. A headless app shares none, not even the general one. What isn't on the Mac's is in SkyRoom's memory and gone with it.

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

- A connection has pasteboards of its own until the server says that the app has a window, and then keeps what it has until it closes. So a
  copy that arrives after the app's end goes where the app's others went. A process that the app starts itself has its own.
- On a save it connects to the data provider before it replies, or the client may drop the provider and lose the copy. It pulls
  the data after the reply, because the client's main thread may be waiting while its provider needs that thread.
- `public.url` is a binary property list `[string, base]` on iOS and plain UTF-8 on the Mac.
- `UIPasteboardChangedNotification` fires only for the app's own changes, as on iOS. Others show as a new `changeCount`.
- The Mac has no notification for a changed pasteboard. SkyRoom looks when it becomes active, and every 0.5 s while it is.
- **Paste in the edit menu** counts a tap only if backboardd signed the touch, so it did nothing here.
  `-[_UIEditMenuContentPresentation wantsPasteTouchAuthenticationInEditMenuListView:]` → NO.

## The Mac's pboard

`/usr/libexec/pboard` holds the pasteboards of all apps, with what the user copied. It can crash when it drops one, and then launchd
starts an empty one. So nothing may make it drop a pasteboard: no `NSPasteboard` or `CFPasteboard` with a name that only SkyRoom uses may
be released, not even in a hidden app.

- CoreFoundation sends `com.apple.pboard.release` when a process frees its `CFPasteboard`: after `releaseGlobally`, or when a framework
  frees one of its own. pboard then drops the pasteboard (`_CFPasteboardStore`) if no other process has it, except for the general one and
  the one for Find. A process that ends, or is killed, drops none.
- When any app that has used a pasteboard quits, `-[NSApplication terminate:]` asks pboard for all promised data
  (`CFPasteboardResolveAllPromisedData`). pboard then queues two blocks, one after the other, for each pasteboard of every app. If the
  release comes between them, the second block has the last reference, and `-[_CFPasteboardStore dealloc]` traps because it runs on the
  store's own queue.
- So a macOS app gets CoreFoundation's own server in its process (`__CFPasteboardStartInProcessServer`), and its sandbox keeps it from pboard.
  Of an iOS app's pasteboards, only the general one and the one for Find are ever in pboard.

## Not supported

- `UIPasteControl`, and the prompt "Allow Paste". Paste in a `UIContextMenuInteraction` is untested.
- Pattern detection finds nothing.
- A process that exits within milliseconds of copying can lose that copy.
