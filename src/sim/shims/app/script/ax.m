// ax.m — the app's accessibility elements as scripts see them (native.ax, used by js/snapshot.js and js/locator.js).
//
// UIKit loads its accessibility support at launch when the ApplicationAccessibilityEnabled setting is on, else never;
// without it a SwiftUI app has no elements at all. SREnsureAX turns it on at first use (axload.m).
//
// collect() walks the windows the way an AX client does: an element (isAccessibilityElement) is a leaf; containers
// give their children through accessibilityElements / accessibilityElementAtIndex:, else their subviews; a modal view
// (accessibilityViewIsModal) hides its siblings. Each element becomes a record:
//   { ref, role, name, value, id, row, traits, selected, disabled, focused, frame, visible, visibleFrame, tapPoint, groups, views?, parts? }
// ref ("e12") names the element object for as long as it lives, so refs stay the same across snapshots; groups are
// the semantic containers it is in, outermost first: { ref, kind, name, id, row, frame, visibleFrame }; views are those with an
// identifier that are no more than that, with how many of the groups are around them as their depth. Frames are in screen points,
// which are the scene points touches take.
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include "bindings.h"
#include "keyboard/keyboard.h"

// ---------------------------------------------------------------- turning on UIKit's accessibility support
// axload.m loads what the screen needs. Where it can't, all of it, as UIKit does at launch: turn
// ApplicationAccessibilityEnabled on for a moment and have UIApplication re-read it. The setting is shared
// (com.apple.Accessibility preferences, every app reads it at launch), so UIKit's bundle, which takes long to load, is
// loaded before, and the setting is turned off even if it was on: an app that quit in between left it so.
static BOOL SREnsureAX(void) {   // YES if UIKit has only begun to load it
  static BOOL done;
  if (done) {
    return NO;
  }
  done = YES;
  SRWatchReuse(@"UITableView", @[ @"dequeueReusableCellWithIdentifier:", @"dequeueReusableCellWithIdentifier:forIndexPath:",
                                  @"dequeueReusableHeaderFooterViewWithIdentifier:" ]);
  SRWatchReuse(@"UICollectionView", @[ @"dequeueReusableCellWithReuseIdentifier:forIndexPath:", @"dequeueReusableSupplementaryViewOfKind:withReuseIdentifier:forIndexPath:",
                                       @"dequeueConfiguredReusableCellWithRegistration:forIndexPath:item:",
                                       @"dequeueConfiguredReusableSupplementaryViewWithRegistration:forIndexPath:" ]);
  SRWatchRefills(@"UITableView", @"_reconfigureCell:forRowAtIndexPath:");
  SRWatchRefills(@"UICollectionView", @"_reconfigureCell:forItemAtIndexPath:");
  if (SRAXStart()) {
    return NO;
  }
  void (*set)(int) = dlsym(RTLD_DEFAULT, "_AXSApplicationAccessibilitySetEnabled");
  if (!set) {
    LOG("no _AXSApplicationAccessibilitySetEnabled: accessibility elements may be missing");
    return NO;
  }
  double t = SRNowMS();
  #pragma clang diagnostic push
  #pragma clang diagnostic ignored "-Warc-performSelector-leaks"
  [UIApplication.sharedApplication performSelector:NSSelectorFromString(@"_accessibilityBundlePrincipalClass")];
  set(1);
  [UIApplication.sharedApplication performSelector:NSSelectorFromString(@"_updateApplicationAccessibility")];
  set(0);
  #pragma clang diagnostic pop
  VLOG("accessibility loaded in %.1f ms", SRNowMS() - t);
  return YES;
}

// ---------------------------------------------------------------- rows
// A list shows another row with the same cell, by asking for one that can be used again. So a cell is another row after that, and a ref
// belongs to the row it was given in (refs.m). That is so after `reloadData` too: nothing tells that the cell shows what it did.
static NSString *gRow;   // the one that is looked at, "" in a list but in none of its cells, nil outside of a list
static __weak UIView *gRowAt;   // the view it was found for

// Also of a view that the walk came to without its cell or list: a table's cell gives what is in a list inside of it itself.
static NSString *SRRowAround(UIView *e) {
  UIView *v = e;
  while (v && v != gRowAt) {
    if ([v isKindOfClass:UITableViewCell.class] || [v isKindOfClass:UICollectionReusableView.class] || [v isKindOfClass:UITableViewHeaderFooterView.class]) {
      return SRRowOf(v);
    }
    if ([v isKindOfClass:UITableView.class] || [v isKindOfClass:UICollectionView.class]) {
      return @"";
    }
    v = v.superview;
  }
  return gRow;
}

// What a record says of it. What is in no cell is like nothing else in the list.
static NSString *SRRowIn(NSString *row, NSString *ref) {
  return row.length ? row : row ? ref : @"";
}

// A view under another tag is another element too: React Native uses it again for one. The tag can be that of a view around it, as of
// what a text field or a switch is in.
static NSString *SRRefOf(id e, NSString *row) {
  UIView *v = [e isKindOfClass:UIView.class] ? e : nil;
  while (v && !v.tag) {
    v = v.superview;
  }
  NSInteger tag = v.tag;
  return SRRefInRow(e, tag ? [NSString stringWithFormat:@"%@ %ld", row ?: @"", (long)tag] : row);
}

// ---------------------------------------------------------------- walking
@interface UIView (SRAllSubviews)
- (NSArray<UIView *> *)_allSubviews;
@end

// `subviews` leaves out the views UIKit itself puts in a view of the app, such as a document app's launch screen.
static NSArray<UIView *> *SRSubviews(UIView *v) {
  return [v respondsToSelector:@selector(_allSubviews)] ? v._allSubviews : v.subviews;
}

// e's children in the order the container gives them; *geometric when it gives none and they are just its subviews
// (in stacking order, which says nothing about reading order).
static NSArray *SRChildren(id e, BOOL *geometric) {
  if (geometric) {
    *geometric = NO;
  }
  NSArray *kids = [e accessibilityElements];
  if (kids) {
    return kids;
  }
  NSInteger n = [e accessibilityElementCount];
  if (n != NSNotFound && n > 0) {
    NSMutableArray *m = [NSMutableArray array];
    for (NSInteger i = 0; i < n; i++) {
      id k = [e accessibilityElementAtIndex:i];
      if (k) {
        [m addObject:k];
      }
    }
    return m;
  }
  if (![e isKindOfClass:UIView.class]) {
    return nil;
  }
  if (geometric) {
    *geometric = YES;
  }
  if (![e isKindOfClass:UITableView.class]) {
    return SRSubviews(e);
  }
  NSMutableArray *parts = [NSMutableArray array];   // the headers among the cells, which an inset table keeps in a view of their own
  for (UIView *v in SRSubviews(e)) {
    [parts addObjectsFromArray:[v isKindOfClass:NSClassFromString(@"UITableViewWrapperView")] ? SRSubviews(v) : @[ v ]];
  }
  return parts;
}

@interface UIView (SRController)
- (UIViewController *)_viewDelegate;   // the controller whose view it is
@end

// The bubble with which WebKit says what is wrong with a field of a page. It is modal and hides its text, which it only announces,
// but the page below takes touches all the time.
static BOOL SRIsPageBubble(UIViewController *c) {
  return c && [NSStringFromClass(c.class) isEqualToString:@"WebValidationBubbleViewController"];
}

static BOOL SRHoldsPageBubble(UIView *v) {
  for (UIViewController *c = v.window.rootViewController.presentedViewController; c; c = c.presentedViewController) {
    if (SRIsPageBubble(c) && c.presentationController.containerView == v) {
      return YES;
    }
  }
  return NO;
}

static BOOL SRHidden(id e) {
  if ([e accessibilityElementsHidden] && !([e isKindOfClass:UIView.class] && SRIsPageBubble([e _viewDelegate]))) {
    return YES;
  }
  if ([e isKindOfClass:UIView.class]) {
    UIView *v = e;
    return v.hidden || v.alpha < 0.01;
  }
  return NO;
}

static NSDictionary *SRRect(CGRect r) {
  return @{ @"x": @(r.origin.x), @"y": @(r.origin.y), @"width": @(r.size.width), @"height": @(r.size.height) };
}

static NSString *SRIdentifierOf(id e) {
  return ([e respondsToSelector:@selector(accessibilityIdentifier)] ? [e accessibilityIdentifier] : nil) ?: @"";
}

// What has the identifier of the container e. Flutter gives it to an object that is no element, the first one in the container.
static id SRIdentified(id e) {
  NSInteger n = [e isKindOfClass:UIView.class] || SRIdentifierOf(e).length ? 0 : [e accessibilityElementCount];
  id first = n > 0 && n != NSNotFound ? [e accessibilityElementAtIndex:0] : nil;
  return first && ![first isAccessibilityElement] && !SRChildren(first, NULL).count ? first : e;
}

static BOOL gWithViews;   // a locator asks for them: a record for each view with an identifier takes time
static NSArray<NSDictionary *> *gViews;   // with an identifier, around what is being collected
static NSMutableArray<NSArray *> *gContainers;   // [group, container, row], of the elements that are being collected
static NSMutableDictionary *SRGroup(id e, NSString *kind, NSString *name, CGRect screen) {
  CGRect f = [e accessibilityFrame], seen = CGRectIntersection(f, screen);
  NSMutableDictionary *group = [@{ @"kind": kind, @"name": name ?: @"", @"id": SRIdentifierOf(e), @"frame": SRRect(f), @"visibleFrame": SRRect(CGRectIsNull(seen) ? CGRectZero : seen) } mutableCopy];
  [gContainers addObject:@[ group, e, gRow ?: NSNull.null ]];
  return group;
}

static void SRAddView(id e, NSArray *groups, CGRect screen) {
  if (SRIdentifierOf(e).length) {
    NSMutableDictionary *view = SRGroup(e, @"view", nil, screen);
    view[@"depth"] = @(groups.count);
    gViews = [gViews ?: @[] arrayByAddingObject:view];
  }
}

// The semantic container e is, if any.
static NSDictionary *SRGroupOf(id e, NSArray *groups, CGRect screen) {
  static Class platter, menu, popover;   // Swift looks through every type for one that a runtime doesn't have
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    platter = NSClassFromString(@"UIKit._UITabBarItemPlatterView");
    menu = NSClassFromString(@"_UIContextMenuView");
    popover = NSClassFromString(@"_UIPopoverView");
  });
  NSString *kind = nil, *name = [e accessibilityLabel], *outer = groups.lastObject[@"kind"];
  UIViewController *shown = [e isKindOfClass:UIView.class] ? [e _viewDelegate] : nil;
  if (shown.presentingViewController.presentedViewController != shown) {
    shown = nil;
  }
  if ([shown isKindOfClass:UIAlertController.class] && ![outer isEqual:@"popover"]) {
    kind = @"dialog";
    name = shown.title;
  } else if (shown && [shown.presentationController isKindOfClass:UISheetPresentationController.class]) {
    kind = @"sheet";
  } else if ([e isKindOfClass:UINavigationBar.class]) {
    kind = @"navigationBar";
  } else if ([e isKindOfClass:UITabBar.class] || ([e accessibilityTraits] & UIAccessibilityTraitTabBar) ||
             [e isKindOfClass:platter]) {   // the iPhone Duo's vertical bar has the tabs only
    kind = @"tabBar";
  } else if ([e isKindOfClass:UIToolbar.class]) {
    kind = @"toolbar";
  } else if ([e isKindOfClass:menu]) {
    kind = @"menu";
  } else if ([e isKindOfClass:popover]) {
    kind = @"popover";
  } else {
    switch ([e accessibilityContainerType]) {
      case UIAccessibilityContainerTypeList:
        kind = @"list";
        break;
      case UIAccessibilityContainerTypeDataTable:
        kind = @"table";
        break;
      case UIAccessibilityContainerTypeLandmark:
        kind = @"landmark";
        break;
      case UIAccessibilityContainerTypeSemanticGroup:
        if (name.length) {
          kind = @"group";
        }
        break;
      default:
        break;
    }
  }
  return kind && !([kind isEqual:@"tabBar"] && [outer isEqual:kind]) ? SRGroup(e, kind, name, screen) : nil;
}

static NSString *SRRoleOf(id e, UIAccessibilityTraits t, NSArray *groups) {
  NSString *onPage = SRWebRole(e);
  if (onPage) {
    return onPage;
  }
  if (t & kSRTraitTextEntry) {
    return t & UIAccessibilityTraitSearchField ? @"searchbox" : @"textbox";
  }
  if (t & UIAccessibilityTraitSearchField) {
    return @"searchbox";
  }
  if ([e isKindOfClass:UISwitch.class] || (t & UIAccessibilityTraitToggleButton)) {
    return @"switch";
  }
  if (t & UIAccessibilityTraitAdjustable) {
    return @"slider";
  }
  if (t & UIAccessibilityTraitKeyboardKey) {
    return @"key";
  }
  if ((t & UIAccessibilityTraitButton) && [[groups valueForKey:@"kind"] containsObject:@"tabBar"]) {
    return @"tab";
  }
  if (t & UIAccessibilityTraitHeader) {
    return @"heading";
  }
  if (t & UIAccessibilityTraitLink) {
    return @"link";
  }
  if (t & (UIAccessibilityTraitButton | kSRTraitBackButton)) {
    return @"button";
  }
  if (t & UIAccessibilityTraitImage) {
    return @"image";
  }
  if (t & UIAccessibilityTraitStaticText) {
    return @"text";
  }
  return @"element";
}

static NSArray<NSString *> *SRTraitNames(UIAccessibilityTraits t) {
  static const struct {
    UIAccessibilityTraits bit;
    const char *name;
  } names[] = {
    { 1 << 0, "button" }, { 1 << 1, "link" }, { 1 << 2, "image" }, { 1 << 3, "selected" }, { 1 << 4, "playsSound" },
    { 1 << 5, "keyboardKey" }, { 1 << 6, "staticText" }, { 1 << 7, "summary" }, { 1 << 8, "notEnabled" },
    { 1 << 9, "updatesFrequently" }, { 1 << 10, "searchField" }, { 1 << 11, "startsMediaSession" }, { 1 << 12, "adjustable" },
    { 1 << 13, "allowsDirectInteraction" }, { 1 << 14, "causesPageTurn" }, { 1 << 15, "tabBar" }, { 1 << 16, "header" },
    { 1ull << 18, "textEntry" }, { 1ull << 21, "isEditing" },
  };
  NSMutableArray *r = [NSMutableArray array];
  for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
    if (t & names[i].bit) {
      [r addObject:@(names[i].name)];
    }
  }
  if (t & UIAccessibilityTraitToggleButton) {
    [r addObject:@"toggleButton"];
  }
  return r;
}

// What a back button outside a navigation bar goes back to: UIKit only names those in one, not the iPhone Duo's.
static NSString *SRBackTitle(UIViewController *vc) {
  for (UIViewController *child in vc.childViewControllers.reverseObjectEnumerator) {
    NSString *title = child.viewIfLoaded.window ? SRBackTitle(child) : nil;
    if (title) {
      return title;
    }
  }
  UINavigationItem *back = [vc isKindOfClass:UINavigationController.class] ? [(UINavigationController *)vc navigationBar].backItem : nil;
  return back ? back.backButtonTitle ?: back.title ?: @"Back" : nil;
}

// VoiceOver's name, which some of iOS's own elements give in no other way: an app in the share sheet
static NSString *SRSpokenName(id e) {
  SEL sel = NSSelectorFromString(@"_accessibilityAXAttributedLabel");
  id label = [e respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(e, sel) : nil;
  return [label isKindOfClass:NSString.class] ? label : [label isKindOfClass:NSAttributedString.class] ? [label string] : nil;
}

// Also those of what it is in, as for VoiceOver: the swipe of a cell. SwiftUI has some of these twice.
static NSArray<UIAccessibilityCustomAction *> *SRActionsOf(id e) {
  SEL sel = NSSelectorFromString(@"_accessibilityCustomActions");
  NSArray *all = ([e respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(e, sel) : [e accessibilityCustomActions]) ?: @[];
  if (![e isKindOfClass:NSClassFromString(@"SwiftUI.AccessibilityNode")]) {
    return all;
  }
  NSMutableDictionary *byName = [NSMutableDictionary dictionary];
  return [all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(UIAccessibilityCustomAction *action, NSDictionary *bindings) {
    byName[action.name] = byName[action.name] ?: action;
    return byName[action.name] == action;
  }]];
}

static NSDictionary *SRRecord(id e, NSArray *groups, CGRect screen) {
  UIAccessibilityTraits t = [e accessibilityTraits];
  NSString *name = [e accessibilityLabel];
  name = name.length ? name : SRSpokenName(e) ?: @"";
  if (!name.length && (t & kSRTraitBackButton) && [e isKindOfClass:UIView.class]) {
    UIViewController *top = [(UIView *)e window].rootViewController;
    while (top.presentedViewController) {
      top = top.presentedViewController;
    }
    name = SRBackTitle(top) ?: @"";
  }
  NSString *role = SRRoleOf(e, t, groups);
  NSString *value = [e accessibilityValue] ?: @"";
  BOOL selected = (t & UIAccessibilityTraitSelected) != 0;
  if ([role isEqual:@"radio"]) {
    selected = [value isEqual:@"1"];
    value = @"";
  } else if ([role isEqual:@"switch"] || [role isEqual:@"checkbox"]) {
    value = [value isEqual:@"1"] ? @"on" : [value isEqual:@"0"] ? @"off" : value;
  }
  NSString *ident = SRIdentifierOf(e);
  BOOL focused = (t & kSRTraitIsEditing) || ([e respondsToSelector:@selector(isFirstResponder)] && [e isFirstResponder]);
  CGRect f = [e accessibilityFrame], vis = CGRectIntersection(f, screen);
  BOOL visible = !CGRectIsNull(vis) && vis.size.width >= 1 && vis.size.height >= 1;
  // where a tap activates it (VoiceOver taps here): the frame's center unless the element says otherwise, e.g. a
  // SwiftUI Toggle row's switch; the visible part's center if that point is off screen
  CGPoint p = [e accessibilityActivationPoint];
  if (!visible || !CGRectContainsPoint(vis, p)) {
    p = CGPointMake(CGRectGetMidX(vis), CGRectGetMidY(vis));
  }
  NSString *ref = SRRefOf(e, gRow);
  NSDictionary *record = @{ @"ref": ref, @"row": SRRowIn(gRow, ref), @"role": role, @"name": name, @"value": value, @"id": ident, @"domId": SRWebDOMID(e) ?: ident,
            @"traits": SRTraitNames(t), @"selected": @(selected),
            @"disabled": @((BOOL)((t & UIAccessibilityTraitNotEnabled) != 0)), @"focused": @(focused),
            @"frame": SRRect(f), @"visible": @(visible), @"visibleFrame": SRRect(visible ? vis : CGRectZero),
            @"tapPoint": visible ? @{ @"x": @(p.x), @"y": @(p.y) } : NSNull.null, @"groups": groups };
  if (!gViews) {
    return record;
  }
  NSMutableDictionary *within = [record mutableCopy];
  within[@"views"] = gViews;
  return within;
}

// e's record, with those of the other parts that can be tapped (a card and the button on it, merged).
static NSDictionary *SRRecordWithParts(id e, NSArray *groups, CGRect screen) {
  NSDictionary *record = SRRecord(e, groups, screen);
  NSArray *others = SROtherParts(e);
  if (!others.count) {
    return record;
  }
  NSMutableArray *parts = [NSMutableArray array];
  for (id part in others) {
    NSMutableDictionary *p = [SRRecord(part, groups, screen) mutableCopy];
    if (![p[@"name"] length]) {   // a card only says what it does in its action, "Show Details"
      p[@"name"] = [part accessibilityCustomActions].firstObject.name ?: @"";
    }
    [parts addObject:p];
  }
  NSMutableDictionary *r = [record mutableCopy];
  r[@"parts"] = parts;
  return r;
}

static BOOL gNewBundles;   // SRCollect came across classes whose accessibility wasn't loaded yet
static NSHashTable<UIView *> *gWebViews;   // and across these web views
static NSHashTable<UIView *> *gRemoteViews;   // and these, which another process draws

// A modal view hides its siblings. A sheet's dimming view, modal too, doesn't hide the sheet next to it but what is behind
// both: iOS 27 says so of the view they are in, iOS 26 doesn't.
static BOOL gBehind;   // collect those too
static BOOL SRHidesSiblings(UIView *v) {
  Class dimming = NSClassFromString(@"UIDimmingView");
  if (gBehind || SRHidden(v) || [v isKindOfClass:dimming]) {
    return NO;
  }
  BOOL hides = v.accessibilityViewIsModal;
  for (UIView *k in SRSubviews(v)) {
    hides = hides || ([k isKindOfClass:dimming] && k.accessibilityViewIsModal && !SRHidden(k));
  }
  return hides && !SRHoldsPageBubble(v);
}

BOOL SRIsBehind(UIView *v) {
  for (; v.superview; v = v.superview) {
    UIView *shown = v;
    for (UIView *k in SRSubviews(v.superview)) {
      shown = SRHidesSiblings(k) ? k : shown;
    }
    if (shown != v) {
      return YES;
    }
  }
  return NO;
}

// Whether v, or a view in it, is a plain color all over the screen.
static BOOL SRFills(UIView *v, CGRect screen) {
  if (SRHidden(v) || v.alpha < 1 || !CGRectContainsRect(UIAccessibilityConvertFrameToScreenCoordinates(v.bounds, v), screen)) {
    return NO;
  }
  CGColorRef color = v.layer.backgroundColor;
  BOOL fills = color && CGColorGetAlpha(color) == 1;
  for (UIView *k in SRSubviews(v)) {
    fills = fills || SRFills(k, screen);
  }
  return fills;
}

static BOOL gWindowHides;   // something is behind a window in front, which the last look left out
// A window in front hides the others as a view hides its siblings: with an alert in it, or by covering them.
static BOOL SRHidesWindowsBehind(UIWindow *w, CGRect screen) {
  if (gBehind || SRHidden(w)) {
    return NO;
  }
  BOOL hides = SRFills(w, screen);
  for (UIView *k in SRSubviews(w)) {
    hides = hides || SRHidesSiblings(k);
  }
  return hides;
}

// An element around what another process draws, the Dynamic Island, is named after what is in there, from left to right: it
// draws the two sides of the island as they get ready and lists them in that order.
static NSDictionary *SRNamedByRemote(NSDictionary *record, UIView *view) {
  if ([record[@"name"] length] || ![view isKindOfClass:UIView.class] || SRProcessRole() != SRRoleSpringBoard) {
    return record;
  }
  if (!SRIsRemoteView(view)) {
    for (UIView *v in view.subviews) {
      record = SRNamedByRemote(record, v);
    }
    return record;
  }
  [gRemoteViews addObject:view];
  NSMutableArray *names = [NSMutableArray array];
  NSArray *sides = [SRRemoteElements(view) sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
    return [@([a accessibilityFrame].origin.x) compare:@([b accessibilityFrame].origin.x)];
  }];
  for (id e in sides) {
    if ([e accessibilityLabel].length) {
      [names addObject:[e accessibilityLabel]];
    }
  }
  NSMutableDictionary *named = [record mutableCopy];
  named[@"name"] = [names componentsJoinedByString:@", "];
  return named;
}

// The only element in a view without one of its own goes by the view's identifier, as React Native gives it to what is around a text.
// What scrolls and what groups elements keep theirs, as there can be more in them a moment later.
static void SRNameAfter(id container, NSArray *groups, NSMutableArray<NSDictionary *> *out, NSUInteger before) {
  NSDictionary *only = out.count == before + 1 ? out.lastObject : nil;
  NSString *ident = only ? SRIdentifierOf(SRIdentified(container)) : nil;
  if (!ident.length || [only[@"id"] length] || ![only[@"groups"] isEqual:groups]) {
    return;
  }
  NSMutableDictionary *named = [only mutableCopy];
  named[@"id"] = ident;
  out[before] = named;
}

static NSUInteger gScrollViews;   // that the walk has gone into
static BOOL SRCollectIn(id e, NSArray *groups, CGRect screen, NSMutableArray *out);   // whether it contains others
// `screen`: the part of it in which `e` can be seen
static void SRCollect(id e, NSArray *groups, CGRect screen, NSMutableArray *out) {
  if (SRHidden(e)) {
    return;
  }
  NSString *row = gRow;
  UIView *at = gRowAt;
  NSArray *views = gViews;
  if ([e isKindOfClass:UIView.class]) {
    gRow = SRRowAround(e);
    gRowAt = e;
  }
  NSUInteger before = out.count, scrollViews = gScrollViews;
  if (SRCollectIn(e, groups, screen, out) && gScrollViews == scrollViews) {
    SRNameAfter(e, groups, out, before);
  }
  gRow = row;
  gRowAt = at;
  gViews = views;
}

static BOOL SRCollectIn(id e, NSArray *groups, CGRect screen, NSMutableArray *out) {
  if (SRAXNeed(e) || ([e isKindOfClass:UIView.class] && SRAXNeed([e nextResponder]))) {
    gNewBundles = YES;
  }
  static Class separator;   // between the columns of a split view: UIKit's own, without a name, also at the edge of the screen
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    separator = NSClassFromString(@"_UISplitViewControllerAdaptiveColumnSeparatorView");
  });
  if ([e isKindOfClass:separator]) {
    return NO;
  }
  if ([e isAccessibilityElement]) {   // AX clients stop here
    NSDictionary *record = SRNamedByRemote(SRRecordWithParts(e, groups, screen), e);
    BOOL saysNothing = [record[@"role"] isEqual:@"element"] && ![record[@"name"] length] && ![record[@"value"] length] && ![record[@"id"] length];
    [out addObjectsFromArray:saysNothing && record[@"parts"] ? record[@"parts"] : @[ record ]];   // the keyboard's dock and its keys
    return NO;
  }
  gScrollViews += [e isKindOfClass:UIScrollView.class];
  screen = SRSeenIn(e, screen);
  if ([e isKindOfClass:NSClassFromString(@"WKWebView")]) {
    [gWebViews addObject:e];
    NSArray *elements = SRPageOf(e).elements, *page = elements ? [groups arrayByAddingObject:SRGroup(e, @"webView", nil, screen)] : nil;
    NSString *row = gRow;
    for (id k in elements) {
      gRow = [NSString stringWithFormat:@"%@ %@", row ?: @"", SRWebNode(k)];
      SRCollect(k, page, CGRectIntersection(screen, SRWebSeen(k)), out);
    }
    gRow = row;
    if (elements) {
      return YES;
    }
  }
  if (SRIsRemoteView(e)) {
    [gRemoteViews addObject:e];
    for (id k in SRRemoteElements(e)) {
      SRCollect(k, groups, screen, out);
    }
    return YES;
  }
  // children before anything else: asked for its label or traits first, UIStepper answers without its buttons
  BOOL geometric;
  NSArray *kids = SRChildren(e, &geometric);
  NSDictionary *g = SRGroupOf(e, groups, screen);
  if (!g && gWithViews) {
    SRAddView(SRIdentified(e), groups, screen);
  }
  groups = g ? [groups arrayByAddingObject:g] : groups;
  NSArray *all = kids;
  for (id k in all) {
    if ([k isKindOfClass:UIView.class] && SRHidesSiblings(k)) {
      kids = @[ k ];
    } else if (kids != all && [k isKindOfClass:UIView.class] && SRHoldsPageBubble(k)) {   // over a page in a sheet
      kids = [kids arrayByAddingObject:k];
    }
  }
  if (!geometric) {
    for (id k in kids) {
      SRCollect(k, groups, screen, out);
    }
    return YES;
  }
  // Subviews: read as VoiceOver does. A navigation bar first and tab bars and toolbars last, the rest top to bottom by
  // where the first of their elements is (so a list's section header comes before its rows).
  NSMutableArray<NSArray *> *parts = [NSMutableArray array];
  NSMutableArray<UIView *> *before = [NSMutableArray array];   // React Native puts an empty view for a <View testID> before what is in it
  NSArray *views = gViews;
  for (UIView *k in kids) {
    for (UIView *v in before) {
      if (CGRectContainsRect(CGRectInset(v.frame, -1, -1), k.frame)) {
        SRAddView(v, groups, screen);
      }
    }
    NSMutableArray *part = [NSMutableArray array];
    SRCollect(k, groups, screen, part);
    if (part.count) {
      [parts addObject:part];
    } else if (gWithViews && !SRHidden(k) && !SRSubviews(k).count && k.accessibilityIdentifier.length) {
      [before addObject:k];
    }
    gViews = views;
  }
  NSUInteger depth = groups.count;
  int (^rank)(NSArray *) = ^int(NSArray *part) {   // by the first group the part is in below this container, or in a sheet there
    NSArray *g = part[0][@"groups"];
    NSUInteger at = g.count > depth && [g[depth][@"kind"] isEqual:@"sheet"] ? depth + 1 : depth;
    NSString *kind = g.count > at ? g[at][@"kind"] : nil;
    return [kind isEqual:@"navigationBar"] ? 0 : [kind isEqual:@"tabBar"] || [kind isEqual:@"toolbar"] ? 2 : 1;
  };
  [parts sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
    int ra = rank(a), rb = rank(b);
    if (ra != rb) {
      return ra < rb ? NSOrderedAscending : NSOrderedDescending;
    }
    double ya = [a[0][@"frame"][@"y"] doubleValue], yb = [b[0][@"frame"][@"y"] doubleValue];
    double xa = [a[0][@"frame"][@"x"] doubleValue], xb = [b[0][@"frame"][@"x"] doubleValue];
    if (fabs(ya - yb) >= 1) {
      return ya < yb ? NSOrderedAscending : NSOrderedDescending;
    }
    return xa < xb ? NSOrderedAscending : xa > xb ? NSOrderedDescending : NSOrderedSame;
  }];
  for (NSArray *part in parts) {
    [out addObjectsFromArray:part];
  }
  return YES;
}

static NSArray *SRCollectWindows(NSArray<UIWindow *> *windows, CGRect screen) {
  NSMutableArray *out = [NSMutableArray array];
  do {   // again with the accessibility of what was found, until all of it is loaded
    gNewBundles = NO;
    gWindowHides = NO;
    [out removeAllObjects];
    gWebViews = [NSHashTable weakObjectsHashTable];
    gRemoteViews = [NSHashTable weakObjectsHashTable];
    gContainers = [NSMutableArray array];
    SRAXUpdateInformation();
    for (UIWindow *w in windows) {
      NSMutableArray *records = [NSMutableArray array];
      if (SRHidesWindowsBehind(w, screen)) {
        gWindowHides = gWindowHides || out.count;
        [out removeAllObjects];
      }
      SRCollect(w, @[], screen, records);
      if (w == SRKeyboardWindow()) {   // it keeps the keys of the keyboard it put away below the screen
        [records filterUsingPredicate:[NSPredicate predicateWithFormat:@"visible == YES"]];
      }
      [out addObjectsFromArray:records];
    }
  } while (gNewBundles);
  for (NSArray *container in gContainers) {   // last, as a snapshot shows no refs of them
    NSString *row = container[2] == NSNull.null ? nil : container[2];
    container[0][@"ref"] = SRRefOf(container[1], row);
    container[0][@"row"] = SRRowIn(row, container[0][@"ref"]);
  }
  gContainers = nil;
  return out;
}

NSArray<NSDictionary *> *SRElementsOfWindow(UIWindow *window) {
  SREnsureAX();
  NSMutableArray *elements = [NSMutableArray array];
  for (NSDictionary *r in SRCollectWindows(@[ window ], window.bounds)) {
    NSMutableDictionary *e = [[r dictionaryWithValuesForKeys:@[ @"ref", @"name", @"value", @"id" ]] mutableCopy];
    [e addEntriesFromDictionary:r[@"frame"]];
    e[@"traits"] = @([SRElementFor(r[@"ref"]) accessibilityTraits]);
    [elements addObject:e];
  }
  return elements;
}

// The raw tree, for finding out what's there: every element (and with `all`, every container) with its class.
static void SRDumpTree(id e, int depth, BOOL all, NSMutableString *out) {
  if (SRHidden(e)) {
    return;
  }
  BOOL leaf = [e isAccessibilityElement];
  if (leaf || all) {
    [out appendFormat:@"%*s%s%@", depth * 2, "", leaf ? "" : "- ", NSStringFromClass([e class])];
    if (leaf) {
      NSString *label = [e accessibilityLabel], *value = [e accessibilityValue];
      [out appendFormat:@" [%@]", [SRTraitNames([e accessibilityTraits]) componentsJoinedByString:@","]];
      if (label.length) {
        [out appendFormat:@" \"%@\"", label];
      }
      if (value.length) {
        [out appendFormat:@" value=\"%@\"", value];
      }
      CGRect f = [e accessibilityFrame];
      [out appendFormat:@" (%.0f,%.0f %.0fx%.0f)", f.origin.x, f.origin.y, f.size.width, f.size.height];
    }
    [out appendString:@"\n"];
  }
  if (leaf) {
    return;
  }
  for (id k in SRChildren(e, NULL)) {
    SRDumpTree(k, depth + (all ? 1 : 0), all, out);
  }
}

// ---------------------------------------------------------------- scrolling an element into view
// Those a finger reaches in `v` and whose content holds the point `p` of the screen, the outer ones first.
static void SRScrollViewsAround(CGPoint p, UIView *v, NSMutableArray<UIScrollView *> *out) {
  if (v.hidden || v.alpha < 0.01) {
    return;
  }
  if ([v isKindOfClass:UIScrollView.class] && ((UIScrollView *)v).scrollEnabled) {
    id<UICoordinateSpace> screen = v.window.screen.coordinateSpace;
    CGRect content = { CGPointZero, ((UIScrollView *)v).contentSize };
    CGRect seen = CGRectIntersection([v convertRect:v.bounds toCoordinateSpace:screen], screen.bounds);
    CGPoint middle = [v.window convertPoint:CGPointMake(CGRectGetMidX(seen), CGRectGetMidY(seen)) fromCoordinateSpace:screen];
    BOOL offscreen = CGRectIsEmpty(seen);   // in an outer one that has yet to scroll
    if (CGRectContainsPoint([v convertRect:content toCoordinateSpace:screen], p) && (offscreen || [[v.window hitTest:middle withEvent:nil] isDescendantOfView:v])) {
      [out addObject:(UIScrollView *)v];
    }
  }
  for (UIView *sub in v.subviews) {
    SRScrollViewsAround(p, sub, out);
  }
}

// VoiceOver's way first (UIKit's accessibility, and SwiftUI's, which knows about lazy stacks, scroll an element into
// view for the VoiceOver cursor). `again`: that didn't do it.
static BOOL SRScrollIntoView(id e, BOOL again) {
  SEL sel = NSSelectorFromString(@"_accessibilityScrollToVisible");
  if (!again && [e respondsToSelector:sel]) {
    #pragma clang diagnostic push
    #pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [e performSelector:sel];
    #pragma clang diagnostic pop
    return YES;
  }
  CGRect r = [e accessibilityFrame];
  NSMutableArray<UIScrollView *> *around = [NSMutableArray array];
  for (UIWindow *w in SRWindows()) {
    SRScrollViewsAround(CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)), w, around);
  }
  for (UIScrollView *sv in around) {
    [sv scrollRectToVisible:CGRectInset([sv convertRect:[e accessibilityFrame] fromCoordinateSpace:sv.window.screen.coordinateSpace], 0, -8) animated:NO];
    [sv layoutIfNeeded];
  }
  return around.count > 0;
}

static UISlider *SRSliderOf(NSString *ref) {
  UISlider *slider = SRElementFor(ref);
  return [slider isKindOfClass:UISlider.class] && slider.maximumValue > slider.minimumValue ? slider : nil;
}

void SRInstallAXBindings(JSValue *native) {
  JSValue *ax = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  ax[@"roles"] = @[ @"button", @"link", @"image", @"heading", @"text", @"textbox", @"searchbox", @"switch", @"checkbox", @"radio", @"combobox", @"slider", @"progressbar",
                    @"tab", @"key", @"element" ];
  ax[@"containers"] = @[ @"dialog", @"sheet", @"popover", @"menu", @"navigationBar", @"tabBar", @"toolbar", @"list", @"table", @"landmark", @"webView", @"group" ];
  // ensure(): turn on UIKit's accessibility support if it isn't yet; true if UIKit goes on loading it in the background
  ax[@"ensure"] = ^BOOL(void) {
    return SREnsureAX();
  };
  // bundleCount(): how many AX bundles are loaded
  ax[@"bundleCount"] = ^double(void) {
    double n = 0;
    for (NSBundle *b in NSBundle.allBundles) {
      if (b.loaded && [b.bundlePath hasSuffix:@".axbundle"]) {
        n++;
      }
    }
    return n;
  };
  // collect(behind, views): the elements; with `behind` also those that something modal hides, with `views` also what views are around them
  ax[@"collect"] = ^JSValue *(BOOL behind, BOOL views) {
    SREnsureAX();
    gBehind = behind;
    gWithViews = views;
    NSArray *elements = SRCollectWindows(SRWindows(), SRActiveScene().coordinateSpace.bounds);
    gBehind = gWithViews = NO;
    return SRToJS(elements);
  };
  // windowHides(): whether the last collect() left something out that is behind another window
  ax[@"windowHides"] = ^BOOL(void) {
    return gWindowHides;
  };
  // refresh(source, done): ask for the elements that other processes have, for the next collect(): the pages of the web
  // views the last one came across (js/webpage.js), and who draws in its views; done() once they have answered. false if
  // there are none.
  ax[@"refresh"] = ^BOOL(NSString *source, JSValue *done) {
    NSArray *webs = gWebViews.allObjects, *remotes = gRemoteViews.allObjects;
    if (!webs.count && !remotes.count) {
      return NO;
    }
    dispatch_group_t answers = dispatch_group_create();
    if (webs.count) {
      dispatch_group_enter(answers);
      SRWebRefresh(webs, source, ^{
        dispatch_group_leave(answers);
      });
    }
    for (UIView *view in remotes) {
      dispatch_group_enter(answers);
      SRRemoteRefresh(view, ^{
        dispatch_group_leave(answers);
      });
    }
    dispatch_group_notify(answers, dispatch_get_main_queue(), SRInScript(^{
      [done callWithArguments:@[]];
    }));
    return YES;
  };
  ax[@"tree"] = ^NSString *(BOOL all) {
    SREnsureAX();
    NSMutableString *out = [NSMutableString string];
    for (UIWindow *w in SRWindows()) {
      SRDumpTree(w, 0, all, out);
    }
    return out;
  };
  // adopt(ref, old): the element with `ref` goes by `old` from now on, if old's element is gone
  ax[@"adopt"] = ^BOOL(NSString *ref, NSString *old) {
    return SRAdoptRef(ref, old);
  };
  // tapPoint(ref): where a tap on it goes, { x, y, page: in a web page, points: also where else there }, { covered: "what is in the way" } or { animated: true } (axtap.m)
  ax[@"tapPoint"] = ^JSValue *(NSString *ref) {
    id e = SRElementFor(ref);
    return SRToJS(e ? SRTapPoint(e) : nil);
  };
  ax[@"touchSize"] = ^JSValue *(NSString *ref, double most) {
    return SRToJS(SRTouchSize(SRElementFor(ref), most));
  };
  ax[@"isOnKeyboard"] = ^BOOL(NSString *ref) {
    return SRIsOnKeyboard(SRElementFor(ref));
  };
  // scrollIntoView(ref, again): false if the element is gone or nothing could scroll it
  ax[@"scrollIntoView"] = ^BOOL(NSString *ref, BOOL again) {
    id e = SRElementFor(ref);
    return e ? SRScrollIntoView(e, again) : NO;
  };
  // activate(ref): the element's accessibility action (what a VoiceOver double tap does)
  ax[@"activate"] = ^BOOL(NSString *ref) {
    id e = SRElementFor(ref);
    return e ? [e accessibilityActivate] : NO;
  };
  // actions(ref): the names of its custom actions
  ax[@"actions"] = ^(NSString *ref) {
    return [SRActionsOf(SRElementFor(ref)) valueForKey:@"name"];
  };
  // act(ref, name): the one of that name
  ax[@"act"] = ^(NSString *ref, NSString *name) {
    UIAccessibilityCustomAction *action = [SRActionsOf(SRElementFor(ref)) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"name == %@", name]].firstObject;
    if (action.actionHandler) {
      action.actionHandler(action);
    } else {
      [UIApplication.sharedApplication sendAction:action.selector to:action.target from:action forEvent:nil];
    }
  };
  // adjust(ref, up): VoiceOver's swipe up or down on an adjustable element
  ax[@"adjust"] = ^(NSString *ref, BOOL up) {
    id e = SRElementFor(ref);
    if (up) {
      [e accessibilityIncrement];
    } else {
      [e accessibilityDecrement];
    }
  };
  // slider(ref): how far a UISlider is between its least and its greatest value, 0 to 1; undefined for other elements
  ax[@"slider"] = ^JSValue *(NSString *ref) {
    UISlider *slider = SRSliderOf(ref);
    return SRToJS(slider ? @((slider.value - slider.minimumValue) / (slider.maximumValue - slider.minimumValue)) : nil);
  };
  // slide(ref, at): sets it, with the events that a finger sends
  ax[@"slide"] = ^(NSString *ref, double at) {
    UISlider *slider = SRSliderOf(ref);
    [slider sendActionsForControlEvents:UIControlEventTouchDown];
    slider.value = slider.minimumValue + (float)at * (slider.maximumValue - slider.minimumValue);
    [slider sendActionsForControlEvents:UIControlEventValueChanged];
    [slider sendActionsForControlEvents:UIControlEventTouchUpInside];
  };
  native[@"ax"] = ax;
}
