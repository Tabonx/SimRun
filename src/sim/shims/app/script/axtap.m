// axtap.m — where a script's tap on an accessibility element goes, and when the app takes taps at all.
//
// A tap goes to an element's activation point, as a finger and XCUITest do, not to a part with its name: the middle of a
// card with a button on it is the card. Only if nothing there takes taps it goes to a part without a name, as a Menu's,
// which is as wide as its row but opens only from its label. The parts an element was merged from are its
// automationElements (what XCUITest lists below it). A point something else covers is moved to one that isn't: another
// view (a floating tab bar, the keyboard) by UIKit's hit test, a button SwiftUI draws over the element inside the same
// hosting view by VoiceOver's.
#import <UIKit/UIKit.h>
#include "bindings.h"
#include "hid/hid.h"
#include "springboard/springboard.h"

static BOOL SRActs(id e) {
  return ([e accessibilityTraits] & (UIAccessibilityTraitButton | UIAccessibilityTraitLink | UIAccessibilityTraitToggleButton |
                                     UIAccessibilityTraitAdjustable | UIAccessibilityTraitSearchField)) != 0;
}

// What e was merged from; nil if none of it is a button or the like, as in most rows.
static NSArray *SRParts(id e) {
  NSArray *parts = [e respondsToSelector:@selector(automationElements)] ? [e automationElements] : nil;
  for (id part in parts) {
    if (SRActs(part)) {
      return parts;
    }
  }
  return nil;
}

static BOOL SRTakesTapAt(id part, CGPoint p) {
  return (SRActs(part) || [part accessibilityRespondsToUserInteraction]) && CGRectContainsPoint([part accessibilityFrame], p);
}

// The part without a name that acts, as a Menu's, when e's middle takes no taps. nil: e's middle, as for a row that opens
// a page and has a button at its end, and for a UIKit cell, which takes taps without saying so.
static id SRActingPart(id e) {
  if ([e isKindOfClass:UIView.class]) {
    return nil;
  }
  id unnamed = nil;
  for (id part in SRParts(e)) {
    if (SRTakesTapAt(part, [e accessibilityActivationPoint])) {
      return nil;
    }
    unnamed = unnamed ?: SRActs(part) && ![part accessibilityLabel].length ? part : nil;
  }
  return unnamed;
}

NSArray *SROtherParts(id e) {
  NSArray *parts = SRParts(e);
  if (!parts) {
    return nil;
  }
  NSMutableArray *others = [NSMutableArray array];
  id acting = SRActingPart(e);
  for (id part in parts) {
    if (part != acting && ![others containsObject:part] && SRActs(part) && !SRTakesTapAt(part, [e accessibilityActivationPoint])) {
      [others addObject:part];
    }
  }
  return others;
}

CGRect SRSeenIn(id e, CGRect r) {
  if (![e isKindOfClass:UIView.class] || ![e clipsToBounds] || ![e window]) {
    return r;
  }
  r = CGRectIntersection(r, UIAccessibilityConvertFrameToScreenCoordinates([e bounds], e));
  return CGRectIsNull(r) ? CGRectZero : r;
}

static UIView *SRViewOf(id e) {
  while (e && ![e isKindOfClass:UIView.class]) {
    e = [e respondsToSelector:@selector(accessibilityContainer)] ? [e accessibilityContainer] : nil;
  }
  return e;
}

// SwiftUI takes a touch beside a button or a field of its own too. How wide the finger is, it learns from the touch that UIKit
// is finding a view for, and without one it takes only those on them.
@interface _UIHitTestContext : NSObject
+ (instancetype)contextWithPoint:(CGPoint)point radius:(CGFloat)radius;
@end
extern _UIHitTestContext *_UICurrentHitTestContext(void) __attribute__((weak_import));

// Where UIKit keeps it. The function only returns it: adrp x8, page; ldr x0, [x8, offset]
static CFTypeRef *SRCurrentHitTest(void) {
  const uint32_t *code = (void *)_UICurrentHitTestContext;
  if (!code || (code[0] & 0x9f00001f) != 0x90000008 || (code[1] & 0xffc003ff) != 0xf9400100) {
    return NULL;
  }
  int64_t pages = (int64_t)((uint64_t)((code[0] >> 5 & 0x7ffff) << 2 | (code[0] >> 29 & 3)) << 43) >> 43;
  return (CFTypeRef *)(((uintptr_t)code & ~0xfffUL) + pages * 4096 + (code[1] >> 10 & 0xfff) * 8);
}

UIView *SRViewTouchedAt(CGPoint p) {
  UIWindow *w = SRHIDWindowAt(p);
  p = [w convertPoint:p fromCoordinateSpace:w.windowScene.coordinateSpace];
  CFTypeRef *current = SRCurrentHitTest(), before = current ? *current : NULL;
  __attribute__((objc_precise_lifetime)) _UIHitTestContext *finger = nil;
  if (current) {
    finger = [NSClassFromString(@"_UIHitTestContext") contextWithPoint:p radius:SRHID_TOUCH_RADIUS];
    *current = (__bridge CFTypeRef)finger;
  }
  UIView *v = SRHIDHitTest(w, p);
  if (current) {
    *current = before;
  }
  return v;
}

@interface NSObject (SRViewAnimationDelegate)
- (BOOL)_allowsUserInteraction;
@end

// What -[UIView hitTest:withEvent:] asks a view with animations before it goes on to its subviews: the delegate of each.
// If one says no, the hit is the view itself, and the touch is eaten.
BOOL SRDropsTouches(UIView *v) {
  for (; v; v = v.superview) {
    for (NSString *key in v.layer.animationKeys) {
      id delegate = [v.layer animationForKey:key].delegate;
      if ([delegate respondsToSelector:@selector(_allowsUserInteraction)] && ![delegate _allowsUserInteraction]) {
        return YES;
      }
    }
  }
  return NO;
}

// A gesture there is over but not reset: it gets no touch until then. The one that picks an alert's button also takes a tap in the
// alert's text field, and waits there 0.2 s for a second one.
BOOL SREndsGesture(UIView *v) {
  for (; v; v = v.superview) {
    for (UIGestureRecognizer *gesture in v.gestureRecognizers) {
      if (gesture.enabled && gesture.state >= UIGestureRecognizerStateEnded) {
        return YES;
      }
    }
  }
  return NO;
}

@interface UIView (SRAccessibilityHitTest)
- (id)_accessibilityHitTest:(CGPoint)point withEvent:(UIEvent *)event;
@end

// What VoiceOver finds at p.
static id SRElementAt(CGPoint p) {
  UIWindow *w = SRHIDWindowAt(p);
  if (![w respondsToSelector:@selector(_accessibilityHitTest:withEvent:)]) {
    return nil;
  }
  return [w _accessibilityHitTest:[w convertPoint:p fromCoordinateSpace:w.windowScene.coordinateSpace] withEvent:nil];
}

// v takes a touch at p instead of e.
static NSString *SRCoverName(UIView *v, CGPoint p, id e) {
  for (UIView *u = v; u; u = u.superview) {
    if ([u isKindOfClass:UITabBar.class]) {
      return @"the tab bar";
    }
    if (u.accessibilityLabel.length) {
      return [NSString stringWithFormat:@"\"%@\"", u.accessibilityLabel];
    }
  }
  id drawn = v ? SRElementAt(p) : nil;   // by SwiftUI, in v
  if (drawn != e && [drawn accessibilityLabel].length) {
    return [NSString stringWithFormat:@"\"%@\"", [drawn accessibilityLabel]];
  }
  return v ? [@"a " stringByAppendingString:[NSStringFromClass(v.class) componentsSeparatedByString:@"GVS_"][0]] : @"nothing that takes touches";
}

static BOOL SRIsIn(id e, id container) {
  for (int i = 0; e && i < 100; i++) {
    if (e == container) {
      return YES;
    }
    e = [e isKindOfClass:UIView.class] ? [e superview] : [e respondsToSelector:@selector(accessibilityContainer)] ? [e accessibilityContainer] : nil;
  }
  return NO;
}

// The button or the like that takes a tap at p instead of e.
static id SRButtonOver(id e, CGPoint p) {
  id hit = SRElementAt(p);
  if (!hit || !SRActs(hit) || SRIsIn(hit, e) || SRIsIn(e, hit) || [SRParts(e) containsObject:hit]) {
    return nil;
  }
  CGRect mine = [e accessibilityFrame], other = [hit accessibilityFrame];
  if ([hit respondsToSelector:@selector(accessibilityContainer)] && ![[hit accessibilityContainer] isKindOfClass:UIView.class] &&
      other.size.width > mine.size.width && other.size.height > mine.size.height) {
    return nil;   // in a lazy stack SwiftUI gives the lowest: the card that e is on
  }
  // a menu's button is another element than the row that has its name
  NSString *name = [e accessibilityLabel];
  return CGRectContainsRect(other, mine) && (!name.length || [[hit accessibilityLabel] containsString:name]) ? nil : hit;
}

static BOOL SRIsPage(UIView *v) {
  return [v isKindOfClass:NSClassFromString(@"WKContentView")];
}

BOOL SRLetsTouchThrough(UIScrollView *scroll, CGPoint p) {
  CGPoint q = [scroll convertPoint:p fromCoordinateSpace:SRActiveScene().coordinateSpace];
  return scroll.userInteractionEnabled && !scroll.hidden && scroll.alpha >= 0.01 && [scroll pointInside:q withEvent:nil] && ![scroll hitTest:q withEvent:nil];
}

// Whether a touch at p that UIKit gives to v is one on `own`. SwiftUI's hosting view takes those for what is drawn in it, but
// not for the rows of a list in it: a list gets its touches itself, except below the status bar. A web page never
// hears of those its own scroll view gets, for a third of a second after a field got the focus.
static BOOL SRTouchReaches(UIView *v, UIView *own, CGPoint p) {
  if ([v isDescendantOfView:own]) {
    return YES;
  }
  BOOL page = SRIsPage(own) && own.userInteractionEnabled;
  for (UIView *u = own; u; u = u.superview) {
    BOOL scrolls = [u isKindOfClass:UIScrollView.class];
    if (u == v) {
      return !(page && scrolls);
    }
    if (scrolls && u.userInteractionEnabled && !SRLetsTouchThrough((UIScrollView *)u, p)) {
      return NO;
    }
  }
  return NO;
}

NSDictionary *SRTapPoint(id e) {
  id target = SRActingPart(e) ?: e;
  UIView *own = SRViewOf(e);
  CGRect seen = SRActiveScene().coordinateSpace.bounds;
  for (UIView *v = own == e ? own.superview : own; v; v = v.superview) {
    seen = SRSeenIn(v, seen);
  }
  BOOL remote = SRIsRemoteView(own);
  if (remote) {   // touches go through it, to the process that draws there
    while (own.superview && ![own.nextResponder isKindOfClass:UIViewController.class]) {
      own = own.superview;
    }
  }
  CGRect f = CGRectIntersection([target accessibilityFrame], seen);
  if (CGRectIsEmpty(f)) {
    target = e;
    f = CGRectIntersection([e accessibilityFrame], seen);
  }
  CGPoint p = [target accessibilityActivationPoint];
  CGRect whole = [target accessibilityFrame];
  // A row that names another point than its middle, as one with a switch does, takes a tap only there. A text view names
  // its first line, which can be below a bar.
  BOOL onlyThere = CGRectContainsPoint(whole, p) && fabs(p.x - CGRectGetMidX(whole)) > 1 && ![e isKindOfClass:UITextView.class];
  if (!CGRectContainsPoint(f, p)) {
    if (onlyThere) {
      return @{ @"covered": @"the edge of the screen" };
    }
    p = CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f));
  }
  if (SRSpringBoardIsAt(p)) {
    return @{ @"covered": @"what iOS shows over the app (springboard.snapshot() has it)" };
  }
  if (!remote && SRDropsTouches(own)) {
    return @{ @"animated": @YES };
  }
  NSMutableArray *points = [NSMutableArray array];
  NSString *cover = nil;
  CGFloat end = MIN(4 / f.size.width, .05);
  const CGPoint at[] = { { .5, .5 }, { .5, .15 }, { .5, .85 }, { .15, .5 }, { .85, .5 },
                         { 1 - end, .25 }, { end, .75 }, { end, .25 }, { 1 - end, .75 } };   // the last for a link on a page that goes on in the next line
  int others = onlyThere ? 0 : SRIsPage(own) ? 9 : 5;
  for (int i = -1; i < others; i++) {
    CGPoint q = i < 0 ? p : CGPointMake(f.origin.x + f.size.width * at[i].x, f.origin.y + f.size.height * at[i].y);
    UIView *v = SRViewTouchedAt(q);
    BOOL reaches = v && (!own || SRTouchReaches(v, own, q));
    id button = reaches ? SRButtonOver(e, q) : nil;
    if (reaches && !button) {
      [points addObject:@{ @"x": @(q.x), @"y": @(q.y) }];
      if (!SRIsPage(own)) {
        break;
      }
      continue;
    }
    cover = cover ?: button ? [NSString stringWithFormat:@"\"%@\"", [button accessibilityLabel]] : SRCoverName(v, q, e);
  }
  return points.count ? @{ @"x": points[0][@"x"], @"y": points[0][@"y"], @"page": @(SRIsPage(own)), @"points": points } : @{ @"covered": cover };
}

// How wide and high a UIKit control reacts to touches through the point where it takes them, as far as `most` on each side. Its frame
// doesn't tell: a bar button reacts all around it. nil if it isn't one: SwiftUI takes touches 15 points around a button.
NSDictionary *SRTouchSize(id e, CGFloat most) {
  NSDictionary *tap = [e isKindOfClass:UIControl.class] ? SRTapPoint(e) : nil;
  BOOL (^takes)(CGFloat, CGFloat) = ^(CGFloat dx, CGFloat dy) {
    return [SRViewTouchedAt(CGPointMake([tap[@"x"] doubleValue] + dx, [tap[@"y"] doubleValue] + dy)) isDescendantOfView:e];
  };
  if (!tap[@"x"] || !takes(0, 0)) {   // what it is on takes them for one that is only for show
    return nil;
  }
  CGFloat (^reach)(CGFloat, CGFloat) = ^(CGFloat dx, CGFloat dy) {
    CGFloat i = 0;
    while (i < most && takes(dx * (i + 1), dy * (i + 1))) {
      i++;
    }
    return i;
  };
  return @{ @"width": @(reach(-1, 0) + reach(1, 0) + 1), @"height": @(reach(0, -1) + reach(0, 1) + 1) };
}

BOOL SRIsOnKeyboard(id e) {
  for (UIView *v = SRViewOf(e); v; v = v.superview) {
    for (NSString *own in @[ @"UIKeyboard", @"UIKeyboardDockView", @"TUIPredictionView" ]) {
      if ([v isKindOfClass:NSClassFromString(own)]) {
        return YES;
      }
    }
  }
  return NO;
}

static BOOL SRInTransition(UIViewController *vc, NSHashTable *seen) {
  if (!vc || [seen containsObject:vc]) {   // in SpringBoard one can be presented by its own child
    return NO;
  }
  [seen addObject:vc];
  if (vc.transitionCoordinator) {
    return YES;
  }
  for (UIViewController *child in vc.childViewControllers) {
    if (SRInTransition(child, seen)) {
      return YES;
    }
  }
  UIViewController *presented = vc.presentedViewController;
  return presented && presented.presentingViewController == vc && SRInTransition(presented, seen);
}

BOOL SRTransitioning(void) {
  for (UIWindow *w in SRWindows()) {
    if (SRInTransition(w.rootViewController, [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality])) {
      return YES;
    }
  }
  return NO;
}
