#import "mac.h"
#include <Carbon/Carbon.h>
#include <dlfcn.h>

static NSMutableArray<NSString *> *gTakenForFiles;   // launch arguments

NSString *SRMacNoWindow(void) {
  NSString *files = [gTakenForFiles componentsJoinedByString:@"\", \""];
  return SRMacWindows().count ? nil
         : files              ? [NSString stringWithFormat:@"no window is open: each -key takes the next argument as its value, and macOS opens what is left as a file: \"%@\"", files]
                              : @"no window is open";
}
// An app that is launched to open a file doesn't open its usual window.
void SRMacTakeArguments(void) {
  SEL openFile = sel_registerName("_doOpenFile:ok:tryTemp:");
  SRForward(NSApplication.class, openFile, open, void (*)(id, SEL, NSString *, int64_t *, BOOL), ^(NSApplication *app, NSString *file, int64_t *ok, BOOL temporary) {
    gTakenForFiles = gTakenForFiles ?: [NSMutableArray array];
    [gTakenForFiles addObject:file];
    open(app, openFile, file, ok, temporary);
  });
}

// The app is never in front, so AppKit would close an open menu with each app that the user switches to.
static OSStatus Install(EventTargetRef target, EventHandlerUPP handler, ItemCount count, const EventTypeSpec *types, void *data, EventHandlerRef *reference) {
  Dl_info by;
  BOOL closesMenus = count == 1 && types->eventClass == kEventClassApplication && types->eventKind == kEventAppFrontSwitched &&
                     dladdr(handler, &by) && strstr(by.dli_fname, "/AppKit.framework/");
  return InstallEventHandler(target, handler, closesMenus ? 0 : count, types, data, reference);
}
SR_INTERPOSE(Install, InstallEventHandler)

// AppKit itself makes one window key and main, as in an app that is active. The window server and the app in front hear nothing of it.
void SRMacFocus(void) {
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    // posted, not sent: -[NSApplication onFirstEvent] still takes the key state from an app that the window server calls inactive
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeAppKitDefined location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                    windowNumber:0 context:nil subtype:NSEventSubtypeApplicationActivated data1:0 data2:0] atStart:NO];
    // asked when a panel that needs no active app closes: AppKit would then have the app inactive
    SRReplace(NSApplication.class, sel_registerName("_isActiveApp"), ^BOOL(NSApplication *app) {
      return YES;
    });
  }];
  // else a window that is no longer key goes on looking as if it were, like one on another space
  SRReplace(NSWindow.class, sel_registerName("_isInSomeVisibleSpace"), ^BOOL(NSWindow *w) {
    return w.isVisible;
  });
  // the window server would hide each panel of an app that it calls inactive
  SRForward(NSWindow.class, @selector(setHidesOnDeactivate:), hide, void (*)(id, SEL, BOOL), ^(NSWindow *w, BOOL on) {
    hide(w, @selector(setHidesOnDeactivate:), NO);
  });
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
