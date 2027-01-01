// menus.m — the app's menus for scripts: the menu bar, an open menu, and the shortcuts of both. Their records are like those of ax.m.
#import "mac.h"
#include "script/script.h"

@interface NSMenuItem (SRShortcut)
- (NSString *)_unlocalizedKeyEquivalent;
- (NSEventModifierFlags)_unlocalizedKeyEquivalentModifierMask;
@end

@interface NSMenu (SROpen)
- (void)highlightItem:(NSMenuItem *)item;
- (NSRect)_boundsIfOpen;
@end

static NSMenu *gOpenMenu;   // while it holds up everything else
static BOOL gChoosing;

// Not as the user's keyboard has it, on which a Mac's menus depend.
static NSString *ShortcutOf(NSMenuItem *item) {
  NSEventModifierFlags flags = item._unlocalizedKeyEquivalentModifierMask;
  return flags & NSEventModifierFlagFunction ? @"" : SRMacShortcut(item._unlocalizedKeyEquivalent, flags);   // the globe key has no name
}

static NSDictionary *RecordOfItem(NSMenuItem *item, NSArray *groups, BOOL open) {
  CGRect frame = open ? SRMacFrame(item) : CGRectNull;
  // AppKit names it after what it does
  BOOL shown = !CGRectIsNull(frame), named = item.identifier && ![item.identifier isEqual:NSStringFromSelector(item.action)] && ![item.identifier hasPrefix:@"_NS:"];
  frame = shown ? frame : CGRectZero;
  return @{ @"ref": SRRefFor(item), @"role": item.sectionHeader ? @"heading" : @"menuitem", @"name": item.title, @"value": @"", @"id": named ? item.identifier : @"", @"traits": @[ @"AXMenuItem" ],
            @"selected": @((BOOL)(item.state != NSControlStateValueOff)), @"disabled": @((BOOL)!item.enabled), @"focused": @((BOOL)(open && item.highlighted)),
            @"frame": SRMacBox(frame), @"visible": @YES, @"visibleFrame": SRMacBox(frame), @"shortcut": ShortcutOf(item), @"groups": groups,
            @"tapPoint": shown ? @{ @"x": @(CGRectGetMidX(frame)), @"y": @(CGRectGetMidY(frame)) } : NSNull.null };
}

// What AppKit does before it opens one. Whether it is open.
BOOL SRMacPrepare(NSMenu *menu) {
  if (!NSIsEmptyRect(menu._boundsIfOpen)) {
    return YES;
  }
  if ([menu.delegate respondsToSelector:@selector(menuNeedsUpdate:)]) {
    [menu.delegate menuNeedsUpdate:menu];
  }
  [menu update];
  return NO;
}

NSMenuItem *SRMacItemWith(NSString *shortcut, NSMenu *menu, BOOL enabled) {
  SRMacPrepare(menu);
  for (NSMenuItem *item in menu.itemArray) {
    if (item.hidden && !item.allowsKeyEquivalentWhenHidden) {
      continue;
    }
    NSMenuItem *found = item.submenu ? SRMacItemWith(shortcut, item.submenu, enabled) : item.enabled == enabled && [ShortcutOf(item) isEqual:shortcut] ? item : nil;
    if (found) {
      return found;
    }
  }
  return nil;
}
// AppKit compares the characters: for it the "@" of Shift+2 isn't the "2" of an item that wants shift with it.
void SRMacTakeMenus(void) {
  BOOL (*perform)(id, SEL, NSEvent *) = (void *)SRMacMethod(NSMenu.class, @selector(performKeyEquivalent:));
  SRMacReplace(NSMenu.class, @selector(performKeyEquivalent:), ^BOOL(NSMenu *menu, NSEvent *event) {
    NSString *key = event.type == NSEventTypeKeyDown ? SRMacShortcut(event.charactersIgnoringModifiers, event.modifierFlags) : @"none";
    NSMenuItem *item = SRMacItemWith(key, menu, YES);
    if (item) {
      [item.menu performActionForItemAtIndex:[item.menu indexOfItem:item]];
      return YES;
    }
    return !SRMacItemWith(key, menu, NO) && perform(menu, @selector(performKeyEquivalent:), event);   // which takes the key for a disabled one
  });
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    gOpenMenu = n.object;
  }];
  [center addObserverForName:NSMenuDidEndTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    gChoosing = NO;
    gOpenMenu = nil;
  }];
}

static NSDictionary *GroupOfMenu(NSMenu *menu, NSString *title) {
  CGRect frame = CGRectZero;
  for (NSMenuItem *item in menu.itemArray) {
    CGRect f = NSIsEmptyRect(menu._boundsIfOpen) || item.hidden ? CGRectNull : SRMacFrame(item);
    frame = CGRectIsNull(f) ? frame : CGRectIsEmpty(frame) ? f : CGRectUnion(frame, f);
  }
  return @{ @"ref": SRRefFor(menu), @"kind": @"menu", @"name": title, @"frame": SRMacBox(frame), @"visibleFrame": SRMacBox(frame) };
}
// The items of a menu with those of its submenus, open or not.
static void CollectMenu(NSMenu *menu, NSArray *groups, NSMutableArray *out) {
  BOOL open = SRMacPrepare(menu);
  for (NSMenuItem *item in menu.itemArray) {
    if (item.hidden || item.separatorItem) {
      continue;
    }
    if (item.submenu) {
      CollectMenu(item.submenu, [groups arrayByAddingObject:GroupOfMenu(item.submenu, item.title)], out);
    } else {
      [out addObject:RecordOfItem(item, groups, open)];
    }
  }
}

NSMenu *SRMacOpenMenu(void) {
  return gOpenMenu;
}
NSArray<NSDictionary *> *SRMacOpenMenuItems(void) {
  NSMutableArray *items = [NSMutableArray array];
  if (gOpenMenu) {
    CollectMenu(gOpenMenu, @[ GroupOfMenu(gOpenMenu, @"") ], items);
  }
  return gOpenMenu ? items : nil;
}

BOOL SRMacIsChoosing(void) {
  return gChoosing;
}
// Not at once: what an item does may hold up the script, as an alert does, and an open menu has to be gone.
void SRMacChoose(NSMenuItem *item) {
  SRMacNothingCame(nil);
  if (item.menu == gOpenMenu) {   // only the menu itself can tell a pop-up button what was chosen
    gChoosing = YES;   // until it has closed
    [gOpenMenu highlightItem:item];
    SRMacPressReturn();
    return;
  }
  gChoosing = YES;
  id target = item.target;
  SEL action = item.action;
  [gOpenMenu cancelTrackingWithoutAnimation];
  CFRunLoopPerformBlock(CFRunLoopGetMain(), (__bridge CFArrayRef)@[ NSDefaultRunLoopMode, NSModalPanelRunLoopMode ], ^{
    gChoosing = NO;
    if (item.menu) {
      [item.menu performActionForItemAtIndex:[item.menu indexOfItem:item]];
    } else {   // SwiftUI takes the items out of a menu that closes
      [NSApp sendAction:action to:target from:item];
    }
  });
}

void SRMacInstallMenus(JSValue *ax) {
  // menuBar(): the items of the menu bar, in the menus they are in
  ax[@"menuBar"] = ^JSValue *(void) {
    NSMutableArray *out = [NSMutableArray array];
    if (NSApp.mainMenu) {
      CollectMenu(NSApp.mainMenu, @[], out);
    }
    return SRToJS(out);
  };
  // choose(ref): what a click on an item of a menu does
  ax[@"choose"] = ^(NSString *ref) {
    SRMacChoose(SRElementFor(ref));
  };
}
