// status.m — the app's items for the right of the menu bar: NSStatusItem, and MenuBarExtra of SwiftUI. Each has a window of its own that is
// in no picture. What it opens is placed below that window, as in the menu bar.
#import "mac.h"
#import <objc/runtime.h>

@interface NSStatusBar (SRItems)
- (NSArray<NSStatusItem *> *)_statusItems;
@end
@interface NSStatusItem (SRWindow)
- (NSWindow *)_window;
- (void)_beginExpandedInterfaceSession:(double)time;
@end

BOOL SRMacIsStatusItem(NSWindow *window) {
  return [window isKindOfClass:NSClassFromString(@"NSStatusBarWindow")];
}
NSArray<NSWindow *> *SRMacStatusItems(void) {
  NSRect screen = NSScreen.screens.firstObject.frame;
  CGFloat x = NSMaxX(screen) - 200;   // left of those of macOS, so that a menu has its place below the item
  NSMutableArray *windows = [NSMutableArray array];
  for (NSStatusItem *item in NSStatusBar.systemStatusBar._statusItems) {
    NSWindow *window = item._window;
    if (item.visible && window) {
      x -= window.frame.size.width;
      window.alphaValue = 0;
      [window setFrameOrigin:NSMakePoint(x, NSMaxY(screen) - window.frame.size.height)];
      [windows addObject:window];
    }
  }
  return windows;
}

BOOL SRMacToggleStatusItem(NSWindow *window) {
  if (@available(macOS 27, *)) {
    NSStatusItem *item = [window valueForKey:@"statusItem"];
    BOOL opens = item.expandedInterfaceDelegate && !item.menu && !item.expandedInterfaceSession;
    BOOL closes = item.expandedInterfaceSession != nil;
    for (NSStatusItem *open in NSStatusBar.systemStatusBar._statusItems) {
      [open.expandedInterfaceSession cancel];
    }
    if (opens) {
      [item _beginExpandedInterfaceSession:INFINITY];
    }
    return opens || closes;
  }
  return NO;
}

void SRMacTakeStatusItems(void) {
  // else Control Center draws them, and they have no window
  [NSUserDefaults.standardUserDefaults registerDefaults:@{ @"NSStatusItemUseControlCenter": @NO }];
  Method outside = class_getInstanceMethod(NSClassFromString(@"NSStatusBarWindow"), sel_registerName("_cgsPositionManagedByExternalAgent"));
  method_setImplementation(outside, imp_implementationWithBlock(^BOOL(NSWindow *w) {
    return NO;
  }));
  [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResizeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    if (SRMacIsStatusItem(n.object)) {
      SRMacStatusItems();
    }
  }];
}
