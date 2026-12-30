// window.h — showing one of SkyRoom's windows. SkyRoom is in the Dock only while it has one open (server/skyroomd.m).
#pragma once
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN
// `front`: with the focus. Else right behind the window in front, whichever app's that is.
static inline void SROpenWindow(NSWindow *window, BOOL front) {
  if (NSApp.activationPolicy != NSApplicationActivationPolicyRegular) {
    NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
  }
  if (front) {
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    return;
  }
  NSInteger first = 0;
  for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID))) {
    if (![w[(id)kCGWindowLayer] intValue]) {
      first = [w[(id)kCGWindowNumber] integerValue];
      break;
    }
  }
  [window orderWindow:first ? NSWindowBelow : NSWindowAbove relativeTo:first];
}
NS_ASSUME_NONNULL_END
