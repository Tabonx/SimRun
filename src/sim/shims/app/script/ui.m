// ui.m — what scripts do to the app and learn about its screen, beyond accessibility (native.ui, used by js/app.js):
// touches and keys through the hid module (the same path as the window's mouse and keyboard, hid.md), text through the
// textinput module (the app's input method, textinput.md), how many frames have been presented (SimFramebuffer; the UI has settled once that stops moving), the screen's size, and a dump of
// the view hierarchy.
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <objc/message.h>
#include "bindings.h"
#include "hid/hid.h"
#include "render/pace.h"
#include "keyboard/keyboard.h"
#include "scenes/scenes.h"
#include "springboard/springboard.h"
#include "statusbar/statusbar.h"
#include "textinput/textinput.h"
#include "script/platform.h"
#import "common.h"

UIWindowScene *SRActiveScene(void) {
  UIWindowScene *any = nil;
  for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
    if (![s isKindOfClass:UIWindowScene.class]) {
      continue;
    }
    if (s.activationState == UISceneActivationStateForegroundActive) {
      return (UIWindowScene *)s;
    }
    any = (UIWindowScene *)s;
  }
  return any;
}
NSArray<UIWindow *> *SRWindows(void) {   // back to front
  if (SRProcessRole() == SRRoleSpringBoard) {
    return SRShellWindows();
  }
  NSArray<UIWindow *> *windows = [SRHIDWindows(SRActiveScene()) sortedArrayUsingComparator:^NSComparisonResult(UIWindow *x, UIWindow *y) {
    return x.windowLevel < y.windowLevel ? NSOrderedAscending : x.windowLevel > y.windowLevel ? NSOrderedDescending : NSOrderedSame;
  }];
  UIWindow *keyboard = SRKeyboardWindow();
  return keyboard ? [windows arrayByAddingObject:keyboard] : windows;
}

static NSString *SRRect(CGRect r) {
  return [NSString stringWithFormat:@"(%.0f,%.0f %.0fx%.0f)", r.origin.x, r.origin.y, r.size.width, r.size.height];
}
static void SRDumpView(UIView *v, int depth, NSMutableString *out) {
  if (v.hidden || v.alpha == 0) {
    return;
  }
  [out appendFormat:@"%*s%@ %@", depth * 2, "", NSStringFromClass(v.class), SRRect([v convertRect:v.bounds toView:nil])];
  if (v.accessibilityIdentifier.length) {
    [out appendFormat:@" id=%@", v.accessibilityIdentifier];
  }
  [out appendString:@"\n"];
  for (UIView *s in v.subviews) {
    SRDumpView(s, depth + 1, out);
  }
}

static void *SRFramebufferFunction(const char *name) {
  const char *fw = getenv("SIMULATOR_FRAMEBUFFER_FRAMEWORK");
  void *h = fw ? dlopen(fw, RTLD_NOW | RTLD_NOLOAD) : NULL;
  void *f = h ? dlsym(h, name) : NULL;
  if (!f) {
    VLOG("no %s: settling falls back to waiting", name);
  }
  return f;
}
uint64_t (*SRFrameCountFunction(void))(void) {
  static uint64_t (*f)(void);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    f = SRFramebufferFunction("SkyRoomFBFrameCount");
  });
  return f;
}

// `touched`, or what is around the view of that class it is in.
static UIView *SRAround(UIView *touched, Class class) {
  for (UIView *v = touched; v; v = v.superview) {
    if ([v isKindOfClass:class]) {
      touched = v.superview;
    }
  }
  return touched;
}
// What a finger at p on `touched` can move, the innermost first. Those only for VoiceOver are beside each other in `touched`.
static NSArray<UIScrollView *> *SRScrollViewsAt(CGPoint p, UIView *touched) {
  NSMutableArray<UIScrollView *> *found = [NSMutableArray array];
  for (UIScrollView *s in touched.subviews) {
    if ([s isKindOfClass:UIScrollView.class] && SRLetsTouchThrough(s, p)) {
      [found addObject:s];
    }
  }
  [found sortUsingComparator:^NSComparisonResult(UIScrollView *a, UIScrollView *b) {
    return [@(a.bounds.size.width * a.bounds.size.height) compare:@(b.bounds.size.width * b.bounds.size.height)];
  }];
  for (UIView *v = touched; v; v = v.superview) {
    if ([v isKindOfClass:UIScrollView.class]) {
      [found addObject:(UIScrollView *)v];
    }
  }
  return [found filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(UIScrollView *s, NSDictionary *bindings) {
    return s.scrollEnabled;
  }]];
}

// The edge of the scroll view's content toward `edge` of the screen: the other one if it is upside down, as chats turn their lists.
static UIRectEdge SREdgeOf(UIScrollView *s, UIRectEdge edge) {
  BOOL vertical = edge & (UIRectEdgeTop | UIRectEdgeBottom);
  CGPoint from = [s convertPoint:CGPointZero toView:nil], to = [s convertPoint:vertical ? CGPointMake(0, 1) : CGPointMake(1, 0) toView:nil];
  BOOL turned = vertical ? to.y < from.y : to.x < from.x;
  return !turned ? edge : edge ^ (vertical ? UIRectEdgeTop | UIRectEdgeBottom : UIRectEdgeLeft | UIRectEdgeRight);
}

// The one of them that goes on toward `edge`: the innermost one that isn't there yet, else the outermost one. *left: how far it can still go.
static UIScrollView *SRScrollViewToward(UIRectEdge edge, NSArray<UIScrollView *> *views, CGFloat *left) {
  for (UIScrollView *s in views) {
    UIEdgeInsets inset = s.adjustedContentInset;
    CGPoint at = s.contentOffset;
    UIRectEdge own = SREdgeOf(s, edge);
    CGFloat rest = own == UIRectEdgeTop ? at.y + inset.top
                 : own == UIRectEdgeLeft ? at.x + inset.left
                 : own == UIRectEdgeBottom ? s.contentSize.height + inset.bottom - s.bounds.size.height - at.y
                 : s.contentSize.width + inset.right - s.bounds.size.width - at.x;
    if (rest > 1) {
      *left = rest;
      return s;
    }
  }
  *left = 0;
  return views.lastObject;
}

// One only for VoiceOver passes on where it is when iOS scrolls it, which begins and ends with what its delegate hears after a finger.
static void SRScrollBy(UIScrollView *s, CGFloat dx, CGFloat dy, BOOL onlyForVoiceOver) {
  CGPoint to = CGPointMake(s.contentOffset.x + dx, s.contentOffset.y + dy), target = to;
  id<UIScrollViewDelegate> delegate = onlyForVoiceOver ? s.delegate : nil;
  if ([delegate respondsToSelector:@selector(scrollViewWillEndDragging:withVelocity:targetContentOffset:)]) {
    [delegate scrollViewWillEndDragging:s withVelocity:CGPointZero targetContentOffset:&target];
  }
  [s setContentOffset:to animated:NO];
  if ([delegate respondsToSelector:@selector(scrollViewDidEndDecelerating:)]) {
    [delegate scrollViewDidEndDecelerating:s];
  }
}

// How many rows come before the first one on screen and after the last one. Not of other collection views: their cells can be beside each
// other, or in a section that scrolls sideways.
static NSDictionary *SRRowsBeyond(UIScrollView *s) {
  UITableView *table = [s isKindOfClass:UITableView.class] ? (UITableView *)s : nil;
  UICollectionView *list = [NSStringFromClass(s.class) hasSuffix:@"UpdateCoalescingCollectionView"] ? (UICollectionView *)s : nil;   // SwiftUI's List
  NSArray<NSIndexPath *> *seen = [table ? table.indexPathsForVisibleRows : list.indexPathsForVisibleItems sortedArrayUsingSelector:@selector(compare:)];
  if (!seen.count) {
    return nil;
  }
  NSInteger before = seen.firstObject.item, after = -seen.lastObject.item - 1;
  for (NSInteger i = 0, n = table ? table.numberOfSections : list.numberOfSections; i < n; i++) {
    NSInteger rows = table ? [table numberOfRowsInSection:i] : [list numberOfItemsInSection:i];
    before += i < seen.firstObject.section ? rows : 0;
    after += i >= seen.lastObject.section ? rows : 0;
  }
  BOOL turned = SREdgeOf(s, UIRectEdgeTop) != UIRectEdgeTop;
  return @{ @"rowsAbove": @(turned ? after : before), @"rowsBelow": @(turned ? before : after) };
}

static NSMutableDictionary<NSNumber *, NSValue *> *gFingersDown;
static CGPoint gLastTouch;
static const CGFloat kTapSeparation = 45;   // how far apart UIKit lets the two taps of a double tap be (-allowableMovement)
void SRCancelTouches(void) {
  [gFingersDown enumerateKeysAndObjectsUsingBlock:^(NSNumber *finger, NSValue *at, BOOL *stop) {
    SRHIDTouchFinger(finger.intValue, 4, (float)at.CGPointValue.x, (float)at.CGPointValue.y);
  }];
  [gFingersDown removeAllObjects];
}

void SRInstallUIBindings(JSValue *native) {
  gFingersDown = [NSMutableDictionary dictionary];
  JSValue *ui = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  // touch(finger, phase, x, y): phase 1 began, 2 moved, 3 ended, 4 cancelled (hid.h); scene points
  ui[@"touch"] = ^(int finger, int phase, double x, double y) {
    gFingersDown[@(finger)] = phase < 3 ? @(CGPointMake(x, y)) : nil;
    gLastTouch = CGPointMake(x, y);
    SRScriptHolds(@(finger), phase < 3);
    SRScriptPointer(CGPointMake(x, y), phase < 3);
    SRHIDTouchFinger(finger, phase, (float)x, (float)y);
    SRScriptSettle();
  };
  // onWheel(x, y): whether a finger there would turn the wheel of a picker
  ui[@"onWheel"] = ^BOOL(double x, double y) {
    UIView *touched = SRViewTouchedAt(CGPointMake(x, y));
    return SRAround(touched, UIPickerView.class) != touched;
  };
  // scroll(x, y, edge, whole): what a finger there would scroll, but never a wheel, goes on toward "top", "left", "bottom" or "right" by
  // most of a page, which is laid out at once, but no closer to the end than `reserve`, unless `whole`. { left, reserve }: how far it
  // still is; undefined: nothing scrolls there
  ui[@"scroll"] = ^JSValue *(double x, double y, NSString *name, BOOL whole) {
    UIRectEdge edge = 1u << [@[ @"top", @"left", @"bottom", @"right" ] indexOfObject:name];
    BOOL vertical = edge & (UIRectEdgeTop | UIRectEdgeBottom);
    CGFloat left;
    CGPoint p = CGPointMake(x, y);
    UIScrollView *s = SRScrollViewToward(edge, SRScrollViewsAt(p, SRAround(SRViewTouchedAt(p), UIPickerView.class)), &left);
    if (!s) {
      return SRToJS(nil);
    }
    CGFloat length = vertical ? s.bounds.size.height : s.bounds.size.width, reserve = whole ? 0 : MIN(120, length / 4);
    CGFloat by = MIN(left - reserve, length * 0.7);
    if (by > 0) {
      CGFloat sign = SREdgeOf(s, edge) & (UIRectEdgeTop | UIRectEdgeLeft) ? -1 : 1;
      SRScrollBy(s, vertical ? 0 : sign * by, vertical ? sign * by : 0, SRLetsTouchThrough(s, p));
      [CATransaction flush];
      left -= by;
    }
    SEL hide = NSSelectorFromString(@"_hideScrollIndicators");   // UIKit does it too, but almost a second later
    if (left == 0 && [s respondsToSelector:hide]) {
      ((void (*)(id, SEL))objc_msgSend)(s, hide);
    }
    return SRToJS(@{ @"left": @(left), @"reserve": @(reserve) });
  };
  // beyond(): of what scrolls in the middle of the screen, where all its content is { left, right, top, bottom }, where it shows
  // { seenTop, seenBottom }, how far it can go { above, below }, and how many rows a list has there { rowsAbove, rowsBelow }; undefined
  // if nothing does, or only what a menu hides. A text and a wheel are one element each, so it is what scrolls around them.
  ui[@"beyond"] = ^JSValue *(void) {
    CGRect screen = SRScenesScreen().bounds;
    CGPoint middle = CGPointMake(CGRectGetMidX(screen), CGRectGetMidY(screen));
    NSArray *views = SRScrollViewsAt(middle, SRAround(SRAround(SRViewTouchedAt(middle), UIPickerView.class), UITextView.class));
    CGFloat above, below;
    UIScrollView *up = SRScrollViewToward(UIRectEdgeTop, views, &above), *down = SRScrollViewToward(UIRectEdgeBottom, views, &below);
    UIScrollView *s = below ? down : up;
    if (!s || SRIsBehind(s)) {
      return SRToJS(nil);
    }
    CGRect r = [s convertRect:(CGRect){ .size = s.contentSize } toView:nil], seen = [s convertRect:s.bounds toView:nil];
    NSMutableDictionary *d = [@{ @"left": @(CGRectGetMinX(r)), @"right": @(CGRectGetMaxX(r)), @"top": @(CGRectGetMinY(r)), @"bottom": @(CGRectGetMaxY(r)),
                                 @"seenTop": @(CGRectGetMinY(seen)), @"seenBottom": @(CGRectGetMaxY(seen)),
                                 @"above": s == up ? @(above) : @0, @"below": @(below) } mutableCopy];
    [d addEntriesFromDictionary:SRRowsBeyond(s)];
    return SRToJS(d);
  };
  // key(usage, down): a key by its HID usage (page 7), e.g. 0x28 Return, 0xE3 left Command
  ui[@"key"] = ^(uint32_t usage, BOOL down) {
    SRHIDKeyUsage(usage, down);
    SRScriptSettle();
  };
  // afterKeys(fn): fn called once UIKit has handled the keys sent with key() (hid.h); text sent after keys waits for it
  ui[@"afterKeys"] = ^(JSValue *fn) {
    SRHIDAfterKeys(SRInScript(^{
      [fn callWithArguments:@[]];
    }));
  };
  // type(string): into the focused text input, one character at a time, as typed (textinput.h); false if none has focus
  ui[@"type"] = ^BOOL(NSString *text) {
    __block BOOL focused = YES;
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences
                          usingBlock:^(NSString *ch, NSRange r, NSRange er, BOOL *stop) {
      *stop = !(focused = SRTextInsert(ch));
    }];
    return focused;
  };
  // fill(string): the focused text input's text replaced with it (textinput.h); false if none has focus
  ui[@"fill"] = ^BOOL(NSString *text) {
    return SRTextReplaceAll(text);
  };
  // changeCount(): frames presented so far, but for those in which only the text cursor blinked; -1 if SkyRoom's
  // SimFramebuffer isn't there to ask. While a frame takes long to draw it goes up too, as the screen has yet to change.
  ui[@"changeCount"] = ^double(void) {
    static uint64_t (*count)(CGRect);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      count = SRFramebufferFunction("SkyRoomFBChangeCount");
    });
    static double late;
    late += SRRenderIsLate();
    return count ? (double)count(SRTextBlink()) + late : -1;
  };
  ui[@"draw"] = ^{
    SRRenderDraw();
  };
  // transitioning(): a presentation, push or dismissal is running (axtap.m), the scene's settings are changing, or the status
  // bar isn't in its color yet;
  // or SpringBoard, while it is what is shown, has such an animation or an icon to draw
  ui[@"transitioning"] = ^BOOL(void) {
    return SRTransitioning() || SRScenesChanging() || SRRenderMoves() || SRStatusBarSettling() || SRPagesAct() || (SRSpringBoardIsShown() && SRSpringBoardTransitioning(YES));
  };
  ui[@"handlingInput"] = ^BOOL(void) {
    return SRHIDHoldsTouches() || SRKeyboardWorks() || SRWebTaps();
  };
  // dropsTouch(x, y, pulls): an animation of the view there keeps it, and what is in it, from getting a touch (axtap.m).
  // Not one for SpringBoard, which opens the Notification Center and the Control Center over any app, for a finger that
  // pulls down from the top 35 points. SpringBoard drops one itself while an alert or the like comes or goes.
  ui[@"dropsTouch"] = ^BOOL(double x, double y, BOOL pulls) {
    CGPoint p = CGPointMake(x, y);
    if (SRSpringBoardIsAt(p) && SRSpringBoardTransitioning(NO)) {
      return YES;
    }
    BOOL systems = SRSpringBoardIsAt(p) || (pulls && SRSpringBoardPID() && y < 35);
    return !systems && SRDropsTouches(SRViewTouchedAt(p));
  };
  // endsGesture(x, y): a gesture there has yet to get over the last touch (axtap.m). Not for a touch so close to the last one that the two
  // can be a double tap
  ui[@"endsGesture"] = ^BOOL(double x, double y) {
    CGPoint p = CGPointMake(x, y);
    BOOL doubleTaps = hypot(x - gLastTouch.x, y - gLastTouch.y) <= kTapSeparation;
    return !doubleTaps && !SRSpringBoardIsAt(p) && SREndsGesture(SRViewTouchedAt(p));
  };
  ui[@"springBoardIsAt"] = ^BOOL(double x, double y) {
    return SRSpringBoardIsAt(CGPointMake(x, y));
  };
  ui[@"screen"] = ^JSValue *(void) {
    UIWindowScene *scene = SRActiveScene();
    CGRect b = scene.coordinateSpace.bounds;
    return SRToJS(@{ @"width": @(b.size.width), @"height": @(b.size.height), @"scale": @(scene.screen.scale) });
  };
  ui[@"views"] = ^NSString *(void) {
    NSMutableString *out = [NSMutableString string];
    for (UIWindow *w in SRWindows()) {
      SRDumpView(w, 0, out);
    }
    return out;
  };
  native[@"ui"] = ui;
}
