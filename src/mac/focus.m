#import "mac.h"
#import <objc/runtime.h>

// AppKit itself makes one window key and main, as in an app that is active. The window server and the app in front hear nothing of it.
void SRMacFocus(void) {
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    // posted, not sent: -[NSApplication onFirstEvent] still takes the key state from an app that the window server calls inactive
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeAppKitDefined location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                    windowNumber:0 context:nil subtype:NSEventSubtypeApplicationActivated data1:0 data2:0] atStart:NO];
    // asked when a panel that needs no active app closes: AppKit would then have the app inactive
    method_setImplementation(class_getInstanceMethod(NSApplication.class, sel_registerName("_isActiveApp")), imp_implementationWithBlock(^BOOL(NSApplication *app) {
      return YES;
    }));
  }];
  // else a window that is no longer key goes on looking as if it were, like one on another space
  method_setImplementation(class_getInstanceMethod(NSWindow.class, sel_registerName("_isInSomeVisibleSpace")), imp_implementationWithBlock(^BOOL(NSWindow *w) {
    return w.isVisible;
  }));
  // the window server would hide each panel of an app that it calls inactive
  Method hides = class_getInstanceMethod(NSWindow.class, @selector(setHidesOnDeactivate:));
  void (*hide)(id, SEL, BOOL) = (void *)method_getImplementation(hides);
  method_setImplementation(hides, imp_implementationWithBlock(^(NSWindow *w, BOOL on) {
    hide(w, @selector(setHidesOnDeactivate:), NO);
  }));
  // AppKit looks for the next key window among those on the screen
  NSPointerArray *recent = [NSPointerArray weakObjectsPointerArray];
  [center addObserverForName:NSWindowDidBecomeKeyNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    [recent addPointer:(__bridge void *)n.object];
  }];
  [center addObserverForName:NSWindowDidResignKeyNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
      for (NSWindow *w in NSApp.keyWindow ? @[] : recent.allObjects.reverseObjectEnumerator) {
        if (w.isVisible && w.canBecomeKeyWindow) {
          [w makeKeyWindow];
          [w makeMainWindow];
          return;
        }
      }
    });
  }];
}

static NSWindow *BaseOf(NSWindow *window) {
  while (window.sheetParent ?: window.parentWindow) {
    window = window.sheetParent ?: window.parentWindow;
  }
  return window;
}
BOOL SRMacIsKey(NSWindow *window) {
  return BaseOf(window) == BaseOf(NSApp.keyWindow);
}
BOOL SRMacRaise(NSWindow *window) {
  NSWindow *base = BaseOf(window);
  if (NSApp.modalWindow && base != BaseOf(NSApp.modalWindow)) {
    return NO;
  }
  for (NSWindow *front in SRMacWindows()) {   // one can be in front that isn't key
    if (front.level == base.level && !front.ignoresMouseEvents) {
      if (!base.canBecomeKeyWindow || (BaseOf(front) == base && SRMacIsKey(base))) {
        return NO;
      }
      [base makeKeyAndOrderFront:nil];
      return YES;
    }
  }
  return NO;
}
