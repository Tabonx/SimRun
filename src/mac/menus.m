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
- (BOOL)_performKeyEquivalentWithDelegate:(NSEvent *)event;
@end

static NSMenu *gOpenMenu;   // while it holds up everything else
static BOOL gChoosing;
static NSMutableArray<NSMenuItem *> *gListed;   // the last ones a script has seen: a delegate may take them out of a menu that closes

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

// What the delegate of a menu hears before it opens, and after it has closed. AppKit's own way to pretend that one opens also puts in items of
// macOS, such as those for tiling windows, so it isn't used.
static id<NSMenuDelegate> DelegateOf(NSMenu *menu) {
  return menu == NSApp.servicesMenu ? nil : menu.delegate;   // it would list what other apps on this Mac offer
}
static void Fill(NSMenu *menu) {
  id<NSMenuDelegate> delegate = DelegateOf(menu);
  if ([delegate respondsToSelector:@selector(menuNeedsUpdate:)]) {
    [delegate menuNeedsUpdate:menu];
  } else if ([delegate respondsToSelector:@selector(numberOfItemsInMenu:)] && [delegate respondsToSelector:@selector(menu:updateItem:atIndex:shouldCancel:)]) {
    NSInteger count = [delegate numberOfItemsInMenu:menu];   // less than 0: as many as there are
    while (count >= 0 && menu.numberOfItems > count) {
      [menu removeItemAtIndex:menu.numberOfItems - 1];
    }
    while (menu.numberOfItems < count) {
      [menu addItemWithTitle:@"" action:nil keyEquivalent:@""];
    }
    for (NSInteger i = 0; i < count && [delegate menu:menu updateItem:menu.itemArray[i] atIndex:i shouldCancel:NO]; i++) {
    }
  }
}
BOOL SRMacLookInto(NSMenu *menu) {
  if (!NSIsEmptyRect(menu._boundsIfOpen)) {
    return NO;
  }
  Fill(menu);
  if ([DelegateOf(menu) respondsToSelector:@selector(menuWillOpen:)]) {
    [DelegateOf(menu) menuWillOpen:menu];
  }
  [menu update];
  return YES;
}
void SRMacLookAway(NSMenu *menu) {
  if ([DelegateOf(menu) respondsToSelector:@selector(menuDidClose:)]) {
    [DelegateOf(menu) menuDidClose:menu];
  }
}

// The item that a shortcut is of, a disabled one if there is no other. As in AppKit a delegate fills its menu for that, unless it knows the
// shortcuts without the items, and doesn't hear that the menu opens.
NSMenuItem *SRMacItemWith(NSString *shortcut, NSMenu *menu) {
  NSMenuItem *disabled = nil;
  if (NSIsEmptyRect(menu._boundsIfOpen) && ![menu.delegate respondsToSelector:@selector(menuHasKeyEquivalent:forEvent:target:action:)]) {
    Fill(menu);
  }
  [menu update];
  for (NSMenuItem *item in menu.itemArray) {
    if (item.hidden && !item.allowsKeyEquivalentWhenHidden) {
      continue;
    }
    NSMenuItem *found = item.submenu ? SRMacItemWith(shortcut, item.submenu) : [ShortcutOf(item) isEqual:shortcut] ? item : nil;
    if (found.enabled) {
      return found;
    }
    disabled = disabled ?: found;
  }
  return disabled;
}
// AppKit compares the characters: for it the "@" of Shift+2 isn't the "2" of an item that wants shift with it.
void SRMacTakeMenus(void) {
  BOOL (*perform)(id, SEL, NSEvent *) = (void *)SRMacMethod(NSMenu.class, @selector(performKeyEquivalent:));
  SRMacReplace(NSMenu.class, @selector(performKeyEquivalent:), ^BOOL(NSMenu *menu, NSEvent *event) {
    NSString *key = event.type == NSEventTypeKeyDown && !menu.supermenu ? SRMacShortcut(event.charactersIgnoringModifiers, event.modifierFlags) : @"";
    if (!key.length) {   // AppKit goes on to each submenu with the same message
      return perform(menu, @selector(performKeyEquivalent:), event);
    }
    BOOL alone = !NSApp.keyWindow;
    if (alone) {   // input.m expects that nothing takes it
      SRMacNothingCame(nil);
    }
    BOOL taken = [menu _performKeyEquivalentWithDelegate:event];
    NSMenuItem *item = taken ? nil : SRMacItemWith(key, menu);
    if (item.enabled) {
      taken = YES;
      [item.menu performActionForItemAtIndex:[item.menu indexOfItem:item]];
    } else if (!taken && !item) {
      taken = perform(menu, @selector(performKeyEquivalent:), event);   // which takes the key for a disabled one
    }
    if (alone && !taken) {
      SRMacNothingTook(event);
    }
    return taken;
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
  BOOL closed = SRMacLookInto(menu);
  for (NSMenuItem *item in menu.itemArray) {
    if (item.hidden || item.separatorItem) {
      continue;
    }
    if (item.submenu) {
      CollectMenu(item.submenu, [groups arrayByAddingObject:GroupOfMenu(item.submenu, item.title)], out);
    } else {
      [gListed addObject:item];
      [out addObject:RecordOfItem(item, groups, !closed)];
    }
  }
  if (closed) {
    SRMacLookAway(menu);
  }
}
static NSArray<NSDictionary *> *ListMenu(NSMenu *menu, NSArray *groups) {
  NSMutableArray *items = [NSMutableArray array];
  gListed = [NSMutableArray array];
  if (menu) {
    CollectMenu(menu, groups, items);
  }
  return items;
}

NSMenu *SRMacOpenMenu(void) {
  return gOpenMenu;
}
NSArray<NSDictionary *> *SRMacOpenMenuItems(void) {
  return gOpenMenu ? ListMenu(gOpenMenu, @[ GroupOfMenu(gOpenMenu, @"") ]) : nil;
}

BOOL SRMacIsChoosing(void) {
  return gChoosing;
}
// Not at once: what an item does may hold up the script, as an alert does, and an open menu has to be gone.
void SRMacChoose(NSMenuItem *item) {
  SRMacNothingCame(nil);
  if (gOpenMenu && item.menu == gOpenMenu) {   // only the menu itself can tell a pop-up button what was chosen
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
    } else {   // SwiftUI and some delegates take the items out of a menu that closes
      [NSApp sendAction:action to:target from:item];
    }
  });
}

void SRMacInstallMenus(JSValue *ax) {
  // menuBar(): the items of the menu bar, in the menus they are in
  ax[@"menuBar"] = ^JSValue *(void) {
    return SRToJS(ListMenu(NSApp.mainMenu, @[]));
  };
  // choose(ref): what a click on an item of a menu does
  ax[@"choose"] = ^(NSString *ref) {
    SRMacChoose(SRElementFor(ref));
  };
}
