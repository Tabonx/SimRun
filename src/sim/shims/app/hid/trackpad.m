// trackpad.m — the Mac's trackpad and mouse wheel as fingers (docs/hid.md).
#import "internal.h"
#include <mach/mach_time.h>
#include "protocol.h"

// ---------------------------------------------------------------- trackpad scroll / mouse wheel -> a finger
// iPhone UIKit has no pointer: on the device, scrolling is a finger dragging the content, so a scroll becomes a
// dedicated virtual finger (SRHID_SCROLL_FINGER) put down at the cursor that follows the accumulated deltas. Content
// follows the finger: dy > 0 moves the content down (macOS natural-scrolling deltas, NSEvent.scrollingDeltaY).
//
// Trackpad scrolls carry gesture phases, which drive the finger the way a real one moves on glass:
//   mayBegin (fingers rest on the trackpad)  touch down: stops a running deceleration, like touching the screen
//   began / changed                          touch down if needed, then move
//   ended                                    lift. UIKit takes the release velocity from the last moves and flings
//   cancelled (rested, never scrolled)       touch cancelled, so no tap reaches the view under the cursor
//   momentum (after the lift)                dropped: UIKit decelerates with its own physics, exactly as after a real
//                                            flick (rubber-banding, paging, tap-to-stop). Following macOS's momentum
//                                            with the finger would hold the content instead.
// The samples keep the host's event timestamps so the fling velocity matches the gesture, not the delivery jitter.
// Mouse wheels (no phases) are emulated: the finger lifts 120 ms after the last tick, held still first so UIScrollView
// does not fling.
#define SRHID_SCROLL_FINGER 9
enum { kPhaseBegan = 1, kPhaseStationary = 2, kPhaseChanged = 4, kPhaseEnded = 8, kPhaseCancelled = 16, kPhaseMayBegin = 32 };
static float gScrollX, gScrollY;
static uint64_t gScrollSerial;
static bool gScrollPhased;   // the scroll finger belongs to a trackpad gesture (not to wheel emulation)

static uint64_t SRHIDMachTimeFromUptime(double seconds) {   // NSEvent.timestamp -> mach_absolute_time units
  static mach_timebase_info_data_t tb;
  if (!tb.denom) {
    mach_timebase_info(&tb);
  }
  return seconds > 0 ? (uint64_t)(seconds * 1e9 * tb.denom / tb.numer) : 0;
}

static void SRHIDWheelMain(float x, float y, float dx, float dy) {
  SRFinger *f = &gFingers[SRHID_SCROLL_FINGER];
  if (f->down && gScrollPhased) {
    return;   // a trackpad gesture owns the finger
  }
  if (!f->down) {
    gScrollX = x;
    gScrollY = y;
    gScrollPhased = false;
    SRHIDTouchFingerMain(SRHID_SCROLL_FINGER, SRHID_TOUCH_BEGAN, x, y);
    if (!f->down) {
      return;
    }
  }
  gScrollX += dx;
  gScrollY += dy;
  SRHIDTouchFingerMain(SRHID_SCROLL_FINGER, SRHID_TOUCH_MOVED, gScrollX, gScrollY);
  uint64_t serial = ++gScrollSerial;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    if (serial != gScrollSerial || !gFingers[SRHID_SCROLL_FINGER].down) {
      return;
    }
    // kill the velocity before lifting: a few sub-point "still" samples spread over ~60 ms, then lift
    for (int k = 1; k <= 3; k++) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, k * 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (serial != gScrollSerial || !gFingers[SRHID_SCROLL_FINGER].down) {
          return;
        }
        SRHIDTouchFingerMain(SRHID_SCROLL_FINGER, SRHID_TOUCH_MOVED, gScrollX + (k & 1) * 0.05f, gScrollY + (k & 1) * 0.05f);
        if (k == 3) {
          SRHIDTouchFingerMain(SRHID_SCROLL_FINGER, SRHID_TOUCH_ENDED, gScrollX, gScrollY);
        }
      });
    }
  });
}

static void SRHIDTrackpadScrollMain(float x, float y, float dx, float dy, int phase, int momentumPhase, double timestamp) {
  if (!phase && !momentumPhase) {
    SRHIDWheelMain(x, y, dx, dy);
    return;
  }
  if (momentumPhase) {
    return;   // the finger is already up: UIKit's own deceleration takes it from here
  }
  SRFinger *f = &gFingers[SRHID_SCROLL_FINGER];
  uint64_t ts = SRHIDMachTimeFromUptime(timestamp);
  VLOG("trackpad scroll phase=%d d=(%.1f,%.1f) event age %.1f ms", phase, dx, dy,
       ts ? (double)(mach_absolute_time() - ts) / SRHIDMachTimeFromUptime(1e-3) : 0.0);
  if (f->down && !gScrollPhased) {   // a wheel emulation is still settling: end it
    ++gScrollSerial;
    SRHIDTouchFingerAt(SRHID_SCROLL_FINGER, SRHID_TOUCH_ENDED, gScrollX, gScrollY, ts);
  }
  if (phase & (kPhaseMayBegin | kPhaseBegan | kPhaseChanged)) {
    if (!f->down) {
      gScrollX = x;
      gScrollY = y;
      gScrollPhased = true;
      SRHIDTouchFingerAt(SRHID_SCROLL_FINGER, SRHID_TOUCH_BEGAN, x, y, ts);
      if (!f->down) {
        return;
      }
    }
    if (dx || dy) {
      gScrollX += dx;
      gScrollY += dy;
      SRHIDTouchFingerAt(SRHID_SCROLL_FINGER, SRHID_TOUCH_MOVED, gScrollX, gScrollY, ts);
    }
  } else if (phase & (kPhaseEnded | kPhaseCancelled)) {
    if (!f->down) {
      return;
    }
    if (dx || dy) {
      gScrollX += dx;
      gScrollY += dy;
      SRHIDTouchFingerAt(SRHID_SCROLL_FINGER, SRHID_TOUCH_MOVED, gScrollX, gScrollY, ts);
    }
    SRHIDTouchFingerAt(SRHID_SCROLL_FINGER, phase & kPhaseCancelled ? SRHID_TOUCH_CANCELLED : SRHID_TOUCH_ENDED, gScrollX, gScrollY, ts);
  }
  // Safety net: if the gesture's end never arrives (window closed mid-gesture...), cancel the touch after 5 s without
  // input. Cancel, not lift: fingers resting on the trackpad must not turn into a tap on what is under the cursor.
  uint64_t serial = ++gScrollSerial;
  if (f->down) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (serial == gScrollSerial && gFingers[SRHID_SCROLL_FINGER].down) {
        SRHIDTouchFingerMain(SRHID_SCROLL_FINGER, SRHID_TOUCH_CANCELLED, gScrollX, gScrollY);
      }
    });
  }
}
void SRHIDScroll(float x, float y, float dx, float dy) {
  SRHIDOnMain(^{
    SRHIDWheelMain(x, y, dx, dy);
  });
}
void SRHIDTrackpadScroll(float x, float y, float dx, float dy, int phase, int momentumPhase, double timestamp) {
  SRHIDOnMain(^{
    SRHIDTrackpadScrollMain(x, y, dx, dy, phase, momentumPhase, timestamp);
  });
}

// ---------------------------------------------------------------- trackpad magnify / rotate -> two fingers
// A trackpad pinch or rotation becomes two fingers on either side of the cursor (SRHID_PINCH_FINGER, +1), spread by
// the accumulated magnification and turned by the accumulated rotation, so UIPinchGestureRecognizer's scale tracks the
// trackpad's and UIRotationGestureRecognizer's rotation follows the fingers. Magnify and rotate are separate host
// gesture streams that can overlap: the fingers go down when the first starts and lift when the last ends. Both
// fingers must land in the view that should get the gesture (UIKit hit-tests each touch), hence a modest spread.
#define SRHID_PINCH_FINGER 7
static const float kPinchRadius = 50;   // scene points from the cursor to each finger at scale 1
// The fingers start on a diagonal (thumb lower left, index upper right), never level: UIRotationGestureRecognizer's
// angle wraps at ±180° between two exactly horizontal fingers, which reads as a full turn on the first move.
static const float kPinchBaseDegrees = 45;
static struct {
  uint32_t streams;
  float cx, cy, scale, degrees;
} gPinch;
static void SRHIDPinchPlace(int phase) {
  float r = fminf(fmaxf(kPinchRadius * gPinch.scale, 8), 600), a = (kPinchBaseDegrees + gPinch.degrees) * (float)M_PI / 180;
  for (int i = 0; i < 2; i++) {
    float sign = i ? 1 : -1;   // counterclockwise on screen (y down): (r, 0) -> (r cos a, -r sin a)
    SRHIDTouchFingerMain(SRHID_PINCH_FINGER + i, phase, gPinch.cx + sign * r * cosf(a), gPinch.cy - sign * r * sinf(a));
  }
}
static void SRHIDTrackpadGestureMain(int type, float x, float y, float magnification, float degrees, int phase) {
  uint32_t bit = type == SR_GESTURE_ROTATE ? 2 : 1;
  if (phase & (kPhaseBegan | kPhaseChanged)) {
    if (!gPinch.streams) {
      if (gFingers[SRHID_PINCH_FINGER].down || gFingers[SRHID_PINCH_FINGER + 1].down) {
        return;
      }
      gPinch.cx = x;
      gPinch.cy = y;
      gPinch.scale = 1;
      gPinch.degrees = 0;
      SRHIDPinchPlace(SRHID_TOUCH_BEGAN);
    }
    gPinch.streams |= bit;
    if (magnification || degrees) {
      gPinch.scale = fmaxf(gPinch.scale + magnification, 0.05f);
      gPinch.degrees += degrees;
      SRHIDPinchPlace(SRHID_TOUCH_MOVED);
    }
  } else if ((phase & (kPhaseEnded | kPhaseCancelled)) && (gPinch.streams & bit)) {
    gPinch.streams &= ~bit;
    if (!gPinch.streams) {
      SRHIDPinchPlace(phase & kPhaseCancelled ? SRHID_TOUCH_CANCELLED : SRHID_TOUCH_ENDED);
    }
  }
}
void SRHIDTrackpadGesture(int type, float x, float y, float magnification, float rotationDegrees, int phase) {
  SRHIDOnMain(^{
    SRHIDTrackpadGestureMain(type, x, y, magnification, rotationDegrees, phase);
  });
}

// Trackpad smart magnify (two-finger double tap) -> a double tap at the cursor, iOS's zoom gesture.
void SRHIDDoubleTap(float x, float y) {
  SRHIDOnMain(^{
    if (gFingers[0].down) {
      return;
    }
    for (int k = 0; k < 4; k++) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)k * 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        SRHIDTouchFingerMain(0, k & 1 ? SRHID_TOUCH_ENDED : SRHID_TOUCH_BEGAN, x, y);
      });
    }
  });
}
