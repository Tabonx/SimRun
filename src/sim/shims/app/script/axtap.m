// axtap.m — where a script's tap on an accessibility element goes, and when the app takes taps at all.
//
// A touch at an element's activation point isn't always the element's own action. SwiftUI merges a card and the button
// on it into one element that is named after the button and does the button's action, while its middle is the card; a
// Menu in a list row is as wide as the row, but opens only from its label. The parts an element was merged from are its
// automationElements (what XCUITest lists below it), so the tap goes to the part that acts. A point something else covers
// is moved to one that isn't: another view (a floating tab bar, the keyboard) by UIKit's hit test, a button SwiftUI draws
// over the element inside the same hosting view by VoiceOver's.
#import <UIKit/UIKit.h>
#include "script.h"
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

static NSString *SRIdentifier(id e) {
  return [e respondsToSelector:@selector(accessibilityIdentifier)] ? [e accessibilityIdentifier] : nil;
}

static BOOL SRTakesTapAt(id part, CGPoint p) {
  return (SRActs(part) || [part accessibilityRespondsToUserInteraction]) && CGRectContainsPoint([part accessibilityFrame], p);
}

// The part a tap on e is meant for: the button e has its identifier from or is named after, or one without a name, as a
// Menu's, when e's middle takes no taps. nil: e's middle, as for a row that opens a page and has a button at its end.
static id SRActingPart(id e) {
  id first = nil, unnamed = nil;
  BOOL middle = NO;
  for (id part in SRParts(e)) {
    middle = middle || SRTakesTapAt(part, [e accessibilityActivationPoint]);
    if (!SRActs(part)) {
      continue;
    }
    if (SRIdentifier(e).length && [SRIdentifier(part) isEqual:SRIdentifier(e)]) {
      return part;
    }
    NSString *name = [part accessibilityLabel];
    first = first ?: name.length && [[e accessibilityLabel] containsString:name] ? part : nil;
    unnamed = unnamed ?: name.length ? nil : part;
  }
  return first ?: middle ? nil : unnamed;
}

NSArray *SROtherParts(id e) {
  if (!SRParts(e)) {
    return nil;
  }
  NSMutableArray *others = [NSMutableArray array];
  id acting = SRActingPart(e);
  CGPoint middle = [e accessibilityActivationPoint];
  BOOL actsInTheMiddle = !acting || SRTakesTapAt(acting, middle);
  for (id part in SRParts(e)) {
    BOOL inTheMiddle = SRTakesTapAt(part, middle);
    if (part != acting && ![others containsObject:part] && (actsInTheMiddle ? SRActs(part) && !inTheMiddle : SRActs(part) || inTheMiddle)) {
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

UIView *SRViewTouchedAt(CGPoint p) {
  UIWindow *w = SRHIDWindowAt(p);
  return SRHIDHitTest(w, [w convertPoint:p fromCoordinateSpace:w.windowScene.coordinateSpace]);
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

static NSString *SRCoverName(UIView *v) {
  for (UIView *u = v; u; u = u.superview) {
    if ([u isKindOfClass:UITabBar.class]) {
      return @"the tab bar";
    }
    if (u.accessibilityLabel.length) {
      return [NSString stringWithFormat:@"\"%@\"", u.accessibilityLabel];
    }
  }
  return v ? [@"a " stringByAppendingString:[NSStringFromClass(v.class) componentsSeparatedByString:@"GVS_"][0]] : @"nothing that takes touches";
}

@interface UIView (SRAccessibilityHitTest)
- (id)_accessibilityHitTest:(CGPoint)point withEvent:(UIEvent *)event;
@end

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
  UIWindow *w = SRHIDWindowAt(p);
  if (![w respondsToSelector:@selector(_accessibilityHitTest:withEvent:)]) {
    return nil;
  }
  id hit = [w _accessibilityHitTest:[w convertPoint:p fromCoordinateSpace:w.windowScene.coordinateSpace] withEvent:nil];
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

// Whether a touch that UIKit gives to v is one on `own`. SwiftUI's hosting view takes those for what is drawn in it, but
// not for the rows of a list in it: a list gets its touches itself, except below the status bar. A web page never
// hears of those its own scroll view gets, for a third of a second after a field got the focus.
static BOOL SRTouchReaches(UIView *v, UIView *own) {
  if ([v isDescendantOfView:own]) {
    return YES;
  }
  BOOL page = SRIsPage(own) && own.userInteractionEnabled;
  for (UIView *u = own; u; u = u.superview) {
    BOOL scrolls = [u isKindOfClass:UIScrollView.class];
    if (u == v) {
      return !(page && scrolls);
    }
    if (scrolls && u.userInteractionEnabled) {
      return NO;
    }
  }
  return NO;
}

NSDictionary *SRTapPoint(id e) {
  id target = SRActingPart(e) ?: e;
  UIView *own = SRViewOf(e);
  BOOL remote = SRIsRemoteView(own);
  if (remote) {   // touches go through it, to the process that draws there
    while (own.superview && ![own.nextResponder isKindOfClass:UIViewController.class]) {
      own = own.superview;
    }
  }
  CGRect seen = SRActiveScene().coordinateSpace.bounds;
  for (UIView *v = SRViewOf(e) == e ? [e superview] : SRViewOf(e); v; v = v.superview) {
    seen = SRSeenIn(v, seen);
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
  NSString *cover = nil;
  const CGPoint at[] = { { .5, .5 }, { .5, .15 }, { .5, .85 }, { .15, .5 }, { .85, .5 } };
  int others = onlyThere ? 0 : sizeof at / sizeof *at;
  for (int i = -1; i < others; i++) {
    CGPoint q = i < 0 ? p : CGPointMake(f.origin.x + f.size.width * at[i].x, f.origin.y + f.size.height * at[i].y);
    UIView *v = SRViewTouchedAt(q);
    BOOL reaches = v && (!own || SRTouchReaches(v, own));
    id button = reaches ? SRButtonOver(e, q) : nil;
    if (reaches && !button) {
      return @{ @"x": @(q.x), @"y": @(q.y), @"page": @(SRIsPage(own)) };
    }
    cover = cover ?: button ? [NSString stringWithFormat:@"\"%@\"", [button accessibilityLabel]] : SRCoverName(v);
  }
  return @{ @"covered": cover };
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
