// axtap.m — where a script's tap on an accessibility element goes, and when the app takes taps at all.
//
// A touch at an element's activation point isn't always the element's own action. SwiftUI merges a card and the button
// on it into one element that is named after the button and does the button's action, while its middle is the card; a
// Menu in a list row is as wide as the row, but opens only from its label. The parts an element was merged from are its
// automationElements (what XCUITest lists below it), so the tap goes to the part that acts. A point another view covers
// (a floating tab bar, the keyboard) is moved to one that isn't. All of this goes by UIKit's hit test; what SwiftUI draws
// over an element inside the same hosting view can't be told from it.
#import <UIKit/UIKit.h>
#include "script.h"
#include "hid/hid.h"

static BOOL SRActs(id e) {
  return ([e accessibilityTraits] & (UIAccessibilityTraitButton | UIAccessibilityTraitLink | UIAccessibilityTraitToggleButton |
                                     UIAccessibilityTraitAdjustable | UIAccessibilityTraitSearchField)) != 0;
}

static NSArray *SRParts(id e) {
  return [e respondsToSelector:@selector(automationElements)] ? [e automationElements] : nil;
}

static NSString *SRIdentifier(id e) {
  return [e respondsToSelector:@selector(accessibilityIdentifier)] ? [e accessibilityIdentifier] : nil;
}

// The part that does e's action: the one that gave e its identifier, else the first, as SwiftUI chooses.
static id SRActingPart(id e) {
  id first = nil;
  for (id part in SRParts(e)) {
    if (!SRActs(part)) {
      continue;
    }
    if (SRIdentifier(e).length && [SRIdentifier(part) isEqual:SRIdentifier(e)]) {
      return part;
    }
    first = first ?: part;
  }
  return first ?: e;
}

NSArray *SROtherParts(id e) {
  NSMutableArray *others = [NSMutableArray array];
  id acting = SRActingPart(e);
  for (id part in acting == e ? nil : SRParts(e)) {
    CGPoint middle = [e accessibilityActivationPoint];
    BOOL inTheMiddle = [part accessibilityRespondsToUserInteraction] && CGRectContainsPoint([part accessibilityFrame], middle) &&
                       !CGRectContainsPoint([acting accessibilityFrame], middle);
    if (part != acting && (SRActs(part) || inTheMiddle)) {
      [others addObject:part];
    }
  }
  return others;
}

static UIView *SRViewOf(id e) {
  while (e && ![e isKindOfClass:UIView.class]) {
    e = [e respondsToSelector:@selector(accessibilityContainer)] ? [e accessibilityContainer] : nil;
  }
  return e;
}

static UIView *SRViewTouchedAt(CGPoint p) {
  UIWindow *w = SRHIDWindowAt(p);
  return SRHIDHitTest(w, [w convertPoint:p fromCoordinateSpace:w.windowScene.coordinateSpace]);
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

NSDictionary *SRTapPoint(id e) {
  id target = SRActingPart(e);
  UIView *own = SRViewOf(e);
  CGRect f = CGRectIntersection([target accessibilityFrame], SRActiveScene().coordinateSpace.bounds);
  if (CGRectIsEmpty(f)) {
    target = e;
    f = CGRectIntersection([e accessibilityFrame], SRActiveScene().coordinateSpace.bounds);
  }
  CGPoint p = [target accessibilityActivationPoint];
  if (!CGRectContainsPoint(f, p)) {
    p = CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f));
  }
  UIView *cover = nil;
  const CGPoint at[] = { { .5, .5 }, { .5, .15 }, { .5, .85 }, { .15, .5 }, { .85, .5 } };
  for (int i = -1; i < (int)(sizeof at / sizeof *at); i++) {
    CGPoint q = i < 0 ? p : CGPointMake(f.origin.x + f.size.width * at[i].x, f.origin.y + f.size.height * at[i].y);
    UIView *v = SRViewTouchedAt(q);
    if (v && (!own || [v isDescendantOfView:own] || [own isDescendantOfView:v])) {
      return @{ @"x": @(q.x), @"y": @(q.y) };
    }
    cover = i < 0 ? v : cover;
  }
  return @{ @"covered": SRCoverName(cover) };
}

static BOOL SRInTransition(UIViewController *vc) {
  if (vc.transitionCoordinator) {
    return YES;
  }
  for (UIViewController *child in vc.childViewControllers) {
    if (SRInTransition(child)) {
      return YES;
    }
  }
  return vc.presentedViewController.presentingViewController == vc && SRInTransition(vc.presentedViewController);
}

BOOL SRTransitioning(void) {
  for (UIWindow *w in SRWindows()) {
    if (SRInTransition(w.rootViewController)) {
      return YES;
    }
  }
  return NO;
}
