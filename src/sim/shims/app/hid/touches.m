// touches.m — fingers as backboardd's digitizer events, the window each one goes to, and the events of a drag (docs/hid.md).
#import "app.h"
#import "hook.h"
#import "internal.h"
#include <mach/mach_time.h>
#include <pthread.h>
#include "keyboard/keyboard.h"
#include "springboard/springboard.h"

typedef double IOHIDFloat;
extern IOHIDEventRef IOHIDEventCreateDigitizerEvent(CFAllocatorRef, uint64_t ts, uint32_t transducerType, uint32_t index, uint32_t identity,
    uint32_t eventMask, uint32_t buttonMask, IOHIDFloat x, IOHIDFloat y, IOHIDFloat z, IOHIDFloat tipPressure, IOHIDFloat barrelPressure,
    Boolean range, Boolean touch, uint32_t options);
extern IOHIDEventRef IOHIDEventCreateDigitizerFingerEvent(CFAllocatorRef, uint64_t ts, uint32_t index, uint32_t identity, uint32_t eventMask,
    IOHIDFloat x, IOHIDFloat y, IOHIDFloat z, IOHIDFloat tipPressure, IOHIDFloat twist, Boolean range, Boolean touch, uint32_t options);
extern void IOHIDEventAppendEvent(IOHIDEventRef parent, IOHIDEventRef child, uint32_t options);
extern void IOHIDEventSetIntegerValue(IOHIDEventRef, uint32_t field, long value);
extern void IOHIDEventSetFloatValue(IOHIDEventRef, uint32_t field, IOHIDFloat value);
// (event, contextID, systemGesturesPossible, systemGestureStateChange, displayUUID, initialTouchTimestamp, maxForce)
extern void BKSHIDEventSetDigitizerInfo(IOHIDEventRef, uint32_t contextID, Boolean systemGesturePossible, Boolean systemGestureStateChange,
    CFStringRef displayUUID, double initialTouchTimestamp, double maxForce);
extern id BKSHIDEventGetDigitizerAttributes(IOHIDEventRef);
extern void BKSHIDEventSetDigitizerAttributes(IOHIDEventRef, id attributes);
enum { kTransducerFinger = 2, kTransducerHand = 3 };
enum { kMaskRange = 0x1, kMaskTouch = 0x2, kMaskPosition = 0x4, kMaskIdentity = 0x20, kMaskCancel = 0x80 };
#define kFieldDigitizerIsDisplayIntegrated ((11 << 16) | 25)   // kIOHIDEventFieldDigitizerIsDisplayIntegrated
#define kFieldDigitizerMajorRadius ((11 << 16) | 20)
#define kFieldDigitizerMinorRadius ((11 << 16) | 21)

// Arbitrary but stable (UIKit keys some per-device state by sender).
static const uint64_t kDigitizerSenderID = 0x000000010000AB1DULL;

@interface NSObject (SRHIDTouches)
- (UIEvent *)_init;
- (void)_setTimestamp:(NSTimeInterval)timestamp;
- (UIEvent *)_touchesEvent;
- (UIEvent *)_touchesEventForWindow:(UIWindow *)window;
- (long)_pathIndex;
- (NSArray<UITouch *> *)touches;
+ (UIWindow *)_windowWithContextId:(uint32_t)contextId;
- (NSArray<UIWindow *> *)_allWindowsIncludingInternalWindows:(BOOL)internal onlyVisibleWindows:(BOOL)visible;
@end

// ---------------------------------------------------------------- touch routing (what backboardd's hit-test does)
// backboardd picks the CAContext under the finger at touch-down (CAWindowServer contextIdAtPosition) and keeps it for
// the whole touch. In-process we do the UIKit-level equivalent: topmost visible window of the active scene whose
// -hitTest: returns a view. Windows at the same level: later in the scene's list wins.
UIWindowScene *SRHIDScene(void) {
  UIWindowScene *best = nil;
  for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
    if (![s isKindOfClass:UIWindowScene.class]) {
      continue;
    }
    if (!best || s.activationState == UISceneActivationStateForegroundActive) {
      best = (UIWindowScene *)s;
    }
  }
  return best;
}
// With a touches event, as UIKit asks: a window that lets touches through may answer otherwise without one. One of its own
// and of now, as for a new touch: asked again with the same event and time, SwiftUI answers with the view it found before,
// which may be gone.
UIView *SRHIDHitTest(UIWindow *w, CGPoint p) {
  UIEvent *event = [[NSClassFromString(@"UITouchesEvent") alloc] _init];
  [event _setTimestamp:CACurrentMediaTime()];
  return [w hitTest:p withEvent:event];
}
// Back to front among those of the same level. UIKit has the one that came to the front last first.
NSArray<UIWindow *> *SRHIDWindows(UIWindowScene *scene) {
  return [scene _allWindowsIncludingInternalWindows:YES onlyVisibleWindows:YES].reverseObjectEnumerator.allObjects;
}
UIWindow *SRHIDWindowAt(CGPoint p) {
  if (SRProcessRole() == SRRoleSpringBoard) {
    for (UIWindow *w in SRShellWindows().reverseObjectEnumerator) {
      if (SRHIDHitTest(w, [w convertPoint:p fromCoordinateSpace:w.windowScene.coordinateSpace])) {
        return w;
      }
    }
    return nil;
  }
  UIWindowScene *ws = SRHIDScene();
  UIWindow *keyboard = SRKeyboardWindow();
  if (!keyboard.hidden && [keyboard hitTest:p withEvent:nil]) {
    return keyboard;
  }
  NSArray<UIWindow *> *wins = [SRHIDWindows(ws) sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
    return a.windowLevel < b.windowLevel ? NSOrderedDescending : a.windowLevel > b.windowLevel ? NSOrderedAscending : NSOrderedSame;
  }];
  // stable sort keeps original order for equal levels; we want the last-added on top => iterate equal-level runs reversed
  UIWindow *hit = nil;
  CGFloat level = 0;
  BOOL have = NO;
  for (UIWindow *w in wins) {
    if (have && w.windowLevel != level) {
      break;
    }
    if (w.hidden || w.alpha < 0.01 || !w.userInteractionEnabled || ![w _contextId]) {
      continue;
    }
    CGPoint lp = [w convertPoint:p fromCoordinateSpace:ws.coordinateSpace];
    if (SRHIDHitTest(w, lp)) {
      hit = w;
      have = YES;
      level = w.windowLevel;
    }
  }
  return hit ?: ws.keyWindow ?: ws.windows.firstObject;
}

// ---------------------------------------------------------------- the window at a point, for accessibility
// An element finds out whether it can be hit by asking what is at its place. backboardd says whose context is there. Without
// it, the element asks UIWindow, which expects pixels and gets points.
static UIWindow *sr_findWithDisplayPoint(id self, SEL _cmd, CGPoint p) {
  return SRHIDWindowAt(p);
}
static void SRHIDAnswerAccessibility(void) {
  Method m = SRMethod(object_getClass(UIWindow.class), NSSelectorFromString(@"_findWithDisplayPoint:"), "@@:{CGPoint=dd}");
  if (m) {
    method_setImplementation(m, (IMP)sr_findWithDisplayPoint);
  }
}

// ---------------------------------------------------------------- touches
SRFinger gFingers[SRHID_MAX_FINGERS];
static uint32_t gNextIdentity = 2;
static SRHIDDetachedTouchHandler gDetachedHandler;   // a drag owns the detached fingers
static void *gDetachedCtx;

static void SRHIDSend(int finger, int phase, uint64_t ts);
// ts: mach_absolute_time() of the sample (0 = now). UIKit derives touch velocities (fling speed) from these.
static void SRHIDSendTouch(int finger, int phase, float x, float y, uint64_t ts) {
  SRFinger *f = &gFingers[finger];
  if (f->detached && phase != SRHID_TOUCH_BEGAN) {   // taken by a drag: UIKit already saw this touch cancelled
    f->x = x;
    f->y = y;
    if (phase == SRHID_TOUCH_ENDED || phase == SRHID_TOUCH_CANCELLED) {
      f->down = f->detached = false;
    }
    if (gDetachedHandler) {
      gDetachedHandler(phase, x, y, gDetachedCtx);
    }
    return;
  }
  if (phase == SRHID_TOUCH_BEGAN) {
    if (f->down) {
      SRHIDSendTouch(finger, SRHID_TOUCH_ENDED, f->x, f->y, 0); // missing end: close the old touch
    }
    if (SRSpringBoardIsAt(CGPointMake(x, y))) {
      *f = (SRFinger){ .down = true, .shell = true, .x = x, .y = y };
      SRSpringBoardTouch(finger, phase, x, y, true);
      return;
    }
    UIWindow *w = SRHIDWindowAt(CGPointMake(x, y));
    if (!w) {
      VLOG("touch began but no window");
      return;
    }
    // all fingers of one hand event must share the context; join an existing touch's context if any
    uint32_t ctx = [w _contextId];
    for (int i = 0; i < SRHID_SYSTEM_FINGER; i++) {
      if (gFingers[i].down && !gFingers[i].shell) {
        ctx = gFingers[i].ctx;
        break;
      }
    }
    *f = (SRFinger){ .down = true, .x = x, .y = y, .identity = gNextIdentity++, .ctx = ctx };
  } else {
    if (!f->down) {
      return; // moved/ended without began: ignore
    }
    f->x = x;
    f->y = y;
  }
  SRSpringBoardTouch(finger, phase, x, y, false);
  if (f->shell) {
    f->down = phase != SRHID_TOUCH_ENDED && phase != SRHID_TOUCH_CANCELLED;
    return;
  }
  SRHIDSend(finger, phase, ts);
}
static uint64_t gLastTouchTime;
static CFAbsoluteTime gLastTouch;
double SRHIDSinceTouch(void) {
  return CFAbsoluteTimeGetCurrent() - gLastTouch;
}
// Every finger that is down in the same context, with the phase of this one.
static void SRHIDSend(int finger, int phase, uint64_t ts) {
  SRFinger *f = &gFingers[finger];
  bool ending = phase == SRHID_TOUCH_ENDED || phase == SRHID_TOUCH_CANCELLED;
  uint64_t now = mach_absolute_time();
  static mach_timebase_info_data_t tb;
  if (!tb.denom) {
    mach_timebase_info(&tb);
  }
  if (!ts || ts > now || (now - ts) * tb.numer / tb.denom > 250 * NSEC_PER_MSEC) {
    ts = now;   // missing or implausible
  }
  if (ts < gLastTouchTime) {
    ts = gLastTouchTime;   // digitizer time never runs backwards
  }
  gLastTouchTime = ts;
  gLastTouch = CFAbsoluteTimeGetCurrent();
  uint32_t changedMask = phase == SRHID_TOUCH_MOVED ? kMaskPosition : (kMaskRange | kMaskTouch | kMaskIdentity);
  if (phase == SRHID_TOUCH_CANCELLED) {
    changedMask |= kMaskCancel;
  }
  // Hand (parent) event: position of the changed finger, touch/range = any finger still touching after this event.
  bool anyTouching = !ending;
  for (int i = 0; i < SRHID_MAX_FINGERS; i++) {
    if (i != finger && gFingers[i].down && gFingers[i].ctx == f->ctx) {
      anyTouching = true;
    }
  }
  IOHIDEventRef hand = IOHIDEventCreateDigitizerEvent(kCFAllocatorDefault, ts, kTransducerHand, 0, 0, changedMask, 0, f->x, f->y, 0, 0, 0,
                                                      anyTouching, anyTouching, 0);
  IOHIDEventSetIntegerValue(hand, kFieldDigitizerIsDisplayIntegrated, 1);
  for (int i = 0; i < SRHID_MAX_FINGERS; i++) {
    SRFinger *g = &gFingers[i];
    if (!g->down || g->ctx != f->ctx) {
      continue;
    }
    bool changed = i == finger;
    bool touching = !(changed && ending);
    IOHIDEventRef child = IOHIDEventCreateDigitizerFingerEvent(kCFAllocatorDefault, ts, (uint32_t)i + 1, g->identity, changed ? changedMask : 0,
                                                               g->x, g->y, 0, touching ? 1 : 0, 0, touching, touching, 0);
    IOHIDEventSetFloatValue(child, kFieldDigitizerMajorRadius, 5.0);
    IOHIDEventSetFloatValue(child, kFieldDigitizerMinorRadius, 5.0);
    IOHIDEventAppendEvent(hand, child, 0);
    CFRelease(child);
  }
  IOHIDEventSetSenderID(hand, kDigitizerSenderID);
  BKSHIDEventSetDigitizerInfo(hand, f->ctx, false, false, NULL, 0, 0);
  VLOG("touch finger=%d phase=%d (%.1f,%.1f) ctx=0x%x", finger, phase, f->x, f->y, f->ctx);
  [UIApplication.sharedApplication _enqueueHIDEvent:hand];
  CFRelease(hand);
  if (ending) {
    f->down = false;
  }
}

// A lift waits until the finger has been down for UIKit for a moment, and what comes after it waits too: a UISwitch
// ignores a touch shorter than its long press (10 ms), and a main thread that was busy meanwhile gets both at once. The
// run loop fires timers by their dates, so UIKit's, started before ours, comes first however late both are.
static const NSTimeInterval kShortestTouch = 0.02;
static NSTimer *gTouchTimer;   // until then
NSMutableArray<dispatch_block_t> *gHeldTouches;
bool SRHIDHoldsTouches(void) {
  return gTouchTimer != nil;
}
static bool SRHIDTouchesHandled(void) {
  int down = 0, handled = 0;
  NSMutableSet<UIEvent *> *events = [NSMutableSet set];   // one for each scene, as the keyboard and most of SpringBoard have
  for (int i = 0; i < SRHID_MAX_FINGERS; i++) {
    if (!gFingers[i].down || gFingers[i].detached || gFingers[i].shell) {
      continue;
    }
    down++;
    UIWindow *w = [UIWindow _windowWithContextId:gFingers[i].ctx];
    UIEvent *event = w ? [UIApplication.sharedApplication _touchesEventForWindow:w] : nil;
    if (event) {
      [events addObject:event];
    }
  }
  for (UIEvent *event in events) {
    for (UITouch *t in event.allTouches) {
      handled += t.phase != UITouchPhaseEnded && t.phase != UITouchPhaseCancelled;
    }
  }
  return handled >= down;
}
static void SRHIDStartTouchTimer(NSTimeInterval delay, void (^then)(void)) {
  [gTouchTimer invalidate];
  gTouchTimer = [NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer *t) {
    then();
  }];
  [NSRunLoop.mainRunLoop addTimer:gTouchTimer forMode:NSRunLoopCommonModes];
}
static void SRHIDAwaitTouch(int turns) {   // UIKit drops some touches, so not for ever
  SRHIDStartTouchTimer(0.002, ^{
    if (turns > 0 && !SRHIDTouchesHandled()) {
      SRHIDAwaitTouch(turns - 1);
      return;
    }
    SRHIDStartTouchTimer(kShortestTouch, ^{
      gTouchTimer = nil;
      NSArray<dispatch_block_t> *held = gHeldTouches;
      gHeldTouches = nil;
      for (dispatch_block_t send in held) {
        send();
      }
    });
  });
}
void SRHIDTouchFingerAt(int finger, int phase, float x, float y, uint64_t ts) {
  if (finger < 0 || finger >= SRHID_MAX_FINGERS) {
    return;
  }
  if (gTouchTimer && phase != SRHID_TOUCH_CANCELLED && (phase == SRHID_TOUCH_ENDED || gHeldTouches)) {
    gHeldTouches = gHeldTouches ?: [NSMutableArray array];
    [gHeldTouches addObject:^{
      SRHIDTouchFingerAt(finger, phase, x, y, ts);
    }];
    return;
  }
  SRHIDSendTouch(finger, phase, x, y, ts);
  if (phase == SRHID_TOUCH_BEGAN) {
    SRHIDAwaitTouch(100);
  }
}
void SRHIDTouchFingerMain(int finger, int phase, float x, float y) {
  SRHIDTouchFingerAt(finger, phase, x, y, 0);
}

// A main thread that was blocked gets to UIKit's timer for a long press before a lift that came in the meantime: a tap
// would be a long press. So a late timer lets what is queued go first, and counts only if the same touch still goes on.
// Every touch is long enough for a shorter one, such as a UISwitch's, so that counts at once.
static void (*gEnoughTimeElapsed)(id, SEL, id);
static void SRHIDEndLongPress(UILongPressGestureRecognizer *press, UITouch *touch, SEL selector, id timer) {
  if (gHeldTouches) {
    [gHeldTouches addObject:^{
      SRHIDEndLongPress(press, touch, selector, timer);
    }];
    return;
  }
  NSArray<UITouch *> *touches = [press touches];
  for (UITouch *t in touches) {
    long finger = [t _pathIndex] - 1;
    if (finger >= 0 && finger < SRHID_MAX_FINGERS && gFingers[finger].identity && !gFingers[finger].down) {
      return;   // UIKit has yet to hear of it
    }
  }
  if ([touches containsObject:touch] && press.state == UIGestureRecognizerStatePossible) {
    gEnoughTimeElapsed(press, selector, timer);
  }
}
static void SRHIDDelayLongPresses(void) {
  SEL sel = NSSelectorFromString(@"enoughTimeElapsed:");
  SRInstall(UILongPressGestureRecognizer.class, sel, SRSave(gEnoughTimeElapsed), ^(UILongPressGestureRecognizer *self, id timer) {
    UITouch *touch = [self touches].lastObject;
    if (!touch || self.minimumPressDuration <= kShortestTouch || CACurrentMediaTime() - touch.timestamp - self.minimumPressDuration < 0.01) {
      gEnoughTimeElapsed(self, sel, timer);
      return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      SRHIDEndLongPress(self, touch, sel, timer);
    });
  });
}

void SRHIDTakeTouches(void) {
  SRHIDOnMain(^{
    for (int i = 0; i < SRHID_SYSTEM_FINGER; i++) {
      SRFinger *f = &gFingers[i];
      if (f->down && !f->shell && !f->detached) {
        SRHIDSend(i, SRHID_TOUCH_CANCELLED, 0);
        f->down = f->shell = true;
      }
    }
  });
}

void SRHIDTouchContext(uint32_t context, int finger, int phase, float x, float y) {
  SRHIDOnMain(^{
    SRFinger *f = &gFingers[finger];
    if (phase == SRHID_TOUCH_BEGAN) {
      *f = (SRFinger){ .down = true, .identity = gNextIdentity++, .ctx = context };
    }
    if (f->down) {
      f->x = x;
      f->y = y;
      SRHIDSend(finger, phase, 0);
    }
  });
}

void SRHIDTouchFinger(int finger, int phase, float x, float y) {
  SRHIDOnMain(^{
    SRHIDTouchFingerMain(finger, phase, x, y);
  });
}

// ---------------------------------------------------------------- drag & drop
bool SRHIDDetachTouches(SRHIDDetachedTouchHandler handler, void *ctx) {
  __block bool any = false;
  void (^detach)(void) = ^{
    for (int i = 0; i < SRHID_MAX_FINGERS; i++) {
      SRFinger *f = &gFingers[i];
      if (!f->down || f->detached) {
        continue;
      }
      float x = f->x, y = f->y;
      SRHIDTouchFingerMain(i, SRHID_TOUCH_CANCELLED, x, y);   // UIKit: touch cancelled
      f->down = f->detached = true;                           // still on the glass, now the drag's
      any = true;
    }
    gDetachedHandler = handler;
    gDetachedCtx = ctx;
    VLOG("detached touches for a drag: %d", any);
  };
  if (pthread_main_np()) {
    detach();
  } else {
    dispatch_sync(dispatch_get_main_queue(), detach);
  }
  return any;
}

static void SRHIDDragEventMain(uint32_t sessionID, int locus, float x, float y, bool touching) {
  static const uint32_t kDragIdentity = 0x5ee;   // the drag's own touch path
  UIWindow *w = SRHIDWindowAt(CGPointMake(x, y));
  uint32_t ctx = [w _contextId];
  if (!ctx) {
    VLOG("drag event: no window at (%.1f,%.1f)", x, y);
    return;
  }
  uint64_t ts = mach_absolute_time();
  uint32_t mask = locus == SRHID_DRAG_ENTERED || !touching ? (kMaskRange | kMaskTouch | kMaskIdentity) : kMaskPosition;
  IOHIDEventRef hand = IOHIDEventCreateDigitizerEvent(kCFAllocatorDefault, ts, kTransducerHand, 0, 0, mask, 0, x, y, 0, 0, 0,
                                                      touching, touching, 0);
  IOHIDEventSetIntegerValue(hand, kFieldDigitizerIsDisplayIntegrated, 1);
  IOHIDEventRef child = IOHIDEventCreateDigitizerFingerEvent(kCFAllocatorDefault, ts, 1, kDragIdentity, mask, x, y, 0, touching ? 1 : 0, 0,
                                                             touching, touching, 0);
  IOHIDEventAppendEvent(hand, child, 0);
  CFRelease(child);
  IOHIDEventSetSenderID(hand, kDigitizerSenderID);
  BKSHIDEventSetDigitizerInfo(hand, ctx, false, false, NULL, 0, 0);
  // path attributes for finger 1: which drag session this is and where the drag is relative to the app
  id attrs = BKSHIDEventGetDigitizerAttributes(hand);
  id path = [NSClassFromString(@"BKSHIDEventDigitizerPathAttributes") new];
  [path setValue:@1 forKey:@"pathIndex"];
  [path setValue:@(kDragIdentity) forKey:@"touchIdentifier"];
  [path setValue:@(sessionID) forKey:@"userIdentifier"];
  [path setValue:@(locus) forKey:@"locus"];
  [path setValue:[NSValue valueWithCGPoint:CGPointMake(x, y)] forKey:@"hitTestLocation"];
  [attrs setValue:@[ path ] forKey:@"pathAttributes"];
  BKSHIDEventSetDigitizerAttributes(hand, attrs);
  VLOG("drag event session=%u locus=%d (%.1f,%.1f) touching=%d ctx=0x%x", sessionID, locus, x, y, touching, ctx);
  [UIApplication.sharedApplication _enqueueHIDEvent:hand];
  CFRelease(hand);
}
void SRHIDDragEvent(uint32_t sessionID, int locus, float x, float y, bool touching) {
  SRHIDOnMain(^{
    SRHIDDragEventMain(sessionID, locus, x, y, touching);
  });
}
void SRHIDTouch(int phase, float x, float y) {
  SRHIDTouchFinger(0, phase, x, y);
}


// ---------------------------------------------------------------- gestures from the edge of the screen
// They fail when the finger moves over 100 points between two samples, which it does on a main thread that was busy.
static id sr_none(id self, SEL _cmd, ...) { return nil; }
static void SRHIDAllowJumps(void) {
  Method m = SRMethod(NSClassFromString(@"_UISETeleportFailGestureFeature"), NSSelectorFromString(@"_incorporateSample:"), "@@:");
  if (m) {
    method_setImplementation(m, (IMP)sr_none);
  }
}

void SRHIDTouchesStart(void) {
  SRHIDAnswerAccessibility();
  SRHIDDelayLongPresses();
  SRHIDAllowJumps();
}
