# Drag and drop

Drags work within one app: `UIDragInteraction`, `UIDropInteraction`, SwiftUI's `.draggable`, tables and collections, text from
text fields. In a script `locator.dragTo(other)` drags.

iOS lifts what can be dragged within 450 ms. If the finger hasn't moved 10 points by about 700 ms, a context menu opens instead.
So `dragTo` presses for 550 ms and leaves fast.

## On a device

UIKit talks to **druid** (`com.apple.DragUI.druid.source` and `.destination`) with DragUI's `_DUIServer*` and `_DUIClient*`
protocols. druid needs backboardd and SpringBoard, so it can't run here.

1. **Lift.** `beginDragWithClientSession:configuration:reply:` carries the items as a `PBItemCollection` with a data provider, the
   touches and the previews.
2. **Hand-off.** druid asks for the previews and draws them. Until then the destination ignores drag events
   (`shouldDragEventBeSentToGestureRecognizers`).
3. **Moving.** backboardd takes the finger from the app and sends digitizer events whose path attributes have `userIdentifier`,
   the session, and `locus`: 2 entered, 1 within, 3 exited. No touching child means the drag ended. The first one has the
   destination call `sawFirstDragEventWithSessionID:…`.
4. **Drop.** The destination calls `requestDropWithOperation:layerContext:`, druid `performDropWithItemCollection:…` there. Once
   it has replied, druid takes the previews off the screen, then calls `dragEnded` there and `dragEndedWithOperation:` on the
   source. A destination whose drag ends before it has begun to load the items gets none.

## SkyRoom's version

The drag module (`app/drag/drag.m`) checks in both names in the app's namespace and plays druid.

- NSXPC interfaces must match the client's, so it takes the `remoteObjectInterface` of throwaway `_UIDruidSourceConnection` and
  `_UIDruidDestinationConnection` objects.
- `SRHIDDetachTouches` cancels the app's touch and hands over the finger. The previews are made with UIKit's `-[_DUIImageComponent
  createSnapshotViewForPreview:]`, in a window under the finger.
- Events are held until the hand-off, because UIKit would drop them, and a lost lift would leave the drag hanging. Without an
  answer within 2 s the drag ends.

## Not supported

- Drags between apps, or between an app and the Mac.
- The preview's flight to the target or back, the count badge, adding items to a drag, spring-loaded controls.
