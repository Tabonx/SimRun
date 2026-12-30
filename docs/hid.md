# Touches and keys

The hid module (`shims/app/hid/`: `touches.m`, `trackpad.m`, `keys.m`) gives UIKit the IOHIDEvents that backboardd would, at the method that receives them:
`-[UIApplication _enqueueHIDEvent:]`. Everything after that is UIKit's own: touches, gestures, scrolling, key commands. The
window's mouse, trackpad and keys come in here, and scripts' touches and keys too.

Synthesizing `UITouch` and `UIEvent` objects, as KIF does, bypasses the gesture environment and does nothing for keys. XCTest's
event records need testmanagerd and backboardd.

## The way of an event

```
-[UIApplication _enqueueHIDEvent:] → UIEventFetcher (its filters, off the main thread) → UIEventDispatcher
 main thread: -[UIEventEnvironment UIKitEventForHIDEvent:]
   digitizer (type 11) → UITouchesEvent of the scene whose window has the event's contextID → hit test → gestures, touches
   keyboard (type 3)   → -_handleKeyHIDEvent:usingSyntheticEvent: → presses through the responder chain
                         → unhandled: UIKeyboardImpl → _UIKeyboardStateManager → insertText: on the keyInputDelegate
```

BackBoard's attributes travel in the event's attribute data (`BKSHIDEventSetDigitizerInfo`, `BKSHIDEventSetSimpleInfo`). **Without
a contextID UIKit drops the event silently.**

## Touches

| Field | Value |
|---|---|
| parent | a digitizer event of type hand, `kIOHIDEventFieldDigitizerIsDisplayIntegrated` = 1, range and touch while any finger is down |
| children | a finger event for **every finger that is down**: index, an identity of its own per touch, pressure |
| event mask | began, ended: range, touch, identity (0x23). Moved: position (0x4). Cancelled: with 0x80. Fingers that didn't change: 0 |
| sender ID | fixed, as UIKit keeps touches per sender |
| contextID | of the topmost visible window that hits at touch-down, also UIKit's own that `windows` leaves out. It stays for the whole touch |
| coordinates | points of the scene, also in landscape |

- A finger lifts no sooner than 20 ms after UIKit has handled its touch-down. A busy main thread would see both at once, and
  `UISwitch` ignores a touch under 10 ms. Each scene has its own touches event. In SpringBoard `-[UIApplication _touchesEvent]` is
  nil or lacks the touch.
- A blocked main thread gets to the timer of a `UILongPressGestureRecognizer` before a lift that came meanwhile. When
  `-enoughTimeElapsed:` is late, it waits 20 ms and counts only if the finger is still down.

## Keys

A key is a keyboard event of page 7 with the key window's context. Modifiers are key events too, as GSKeyboard tracks them.

- Mapping is by position, like the Simulator's: UIKit translates with its own US layout.
- AppKit doesn't send key ups to a window while ⌘ is held. The window catches them with an event monitor, or UIKit would ignore
  the next press of that key.
- Text isn't typed as keys. Keys are handled on a later turn of the run loop, text goes in at once. `SRHIDAfterKeys` runs a block
  once the keys sent before it are handled ([textinput.md](textinput.md#keys-and-text-in-order)).
- "failed to fetch device property for senderID" is logged per key and harmless.

## What typing needs from the missing daemons

All but the last are in `shims/app/backboard/keyboard.m`.

| Missing | Symptom | SkyRoom |
|---|---|---|
| `GSEventIsHardwareKeyboardAttached()` reads a notify state of backboardd | the on-screen keyboard | YES, unless `keyboard=software` |
| **Keyboard focus.** `_UIKeyboardFocusAssistant` attaches the keyboard only if a `BKSHIDEventDeliveryPolicyObserver` hears that the scene's token ends the keyboardFocus deferring chain | keys arrive as presses but type nothing | on activation and a new key window it calls `didUpdateDeferringChains:withReply:` on `+[BKSHIDEventObserver sharedInstance]`, with a chain for keyboardFocus and one for system |
| the same on iOS 26, which wants `didUpdateDeferringObservations:` | Escape doesn't close a menu | sent too |
| SpringBoard's keyboard arbiter (`_UIRemoteKeyboards`) | the field loses focus 100 ms after it got it | it never connects: `-queue_failedConnection:` does nothing, `-proxy` is nil. `+enabled` = NO asserts instead |
| assistantd, without a network | AssistantServices asks about offline dictation in a loop that blocks the main thread | `forcedOfflineDictationIsAvailableForLanguage:synchronous:` → NO |
| backboardd's context at a point | `+[UIWindow _findWithDisplayPoint:]` takes pixels and gets points, so XCTest finds no key hittable | the window a touch would go to |

- Before iOS 27 there are older forms: `+[BKSHIDEventDeferringToken tokenForString:]` with the scene's identity token, and
  `didUpdateDeferringChains:` without a reply.
- UIKit's own deferring rules are swallowed by the sink in [scenes.md](scenes.md#what-else-a-launch-needs). With one scene the
  chains here are what backboardd would compute.
- The first focus of a text field loads a tree of frameworks for the autofill controller and blocks the main thread for 0.1 s.
  Keys typed then are lost.

**Input views.** An `inputView` or `inputAccessoryView` is in `UIRemoteKeyboardWindow`, in a scene of its own. The keyboard module
finds it for touches and snapshots. On iOS 27.2 the frame in `UIKeyboardDidChangeFrameNotification` leaves the accessory view out:
240 for an input view of 240 with an accessory of 50, where the Simulator says 290. The layout guide is right.

## The trackpad

The Simulator doesn't turn scrolling into touches: SimulatorKit sends it only to the Digital Crown. iPadOS gets a scroll event
(type 6 with a pointer child), which becomes a `UIScrollEvent` that only some recognizers take. SkyRoom uses real touches, so every
recognizer works:

- **Scroll:** one finger follows the deltas. Resting two fingers is a touch-down, which stops a fling. UIKit computes the fling
  itself, so momentum events are dropped. Samples carry the Mac's timestamps, so a pause before lifting gives no fling. UIKit's
  own rule is 0.13 s.
- **Mouse wheel:** the finger lifts 120 ms after the last tick, without a fling.
- **Pinch and rotate:** two fingers 50 pt either side of the pointer, on a diagonal, because the angle of
  `UIRotationGestureRecognizer` wraps when they are level.
- **Smart magnify:** a double tap.

A button under the pointer highlights while one scrolls, as under a finger. Each pinch finger has to land in the view that should
get the gesture.

## Not supported

- Hover and pointer effects.
- The Mac's keyboard layout for keys that go as keys, and caps lock.
- Focus that moves between several scenes or remote view controllers.
