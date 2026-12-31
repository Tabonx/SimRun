#import "mac.h"
#include "protocol.h"
#include "script/platform.h"
#include "script/script.h"

static mach_port_t gHost;

static NSString *const kNative = @"((native, there) => {"
  "  const missing = () => {"
  "    throw new Error('This works only in iOS apps so far. In a macOS app a script can look: app.snapshot, the locators, expect, app.waitForIdle, app.screenshot; '"
  "                    + 'and it has objc, sleep and console');"
  "  };"
  "  there.network = { available: true, inFlight: () => false, router: ask => ask && missing() };"
  "  for (const name of ['ax', 'network', 'openedURLs', 'settings', 'system', 'ui', 'web']) {"
  "    native[name] = new Proxy(missing, { get: (target, key) => there[name]?.[key] ?? missing });"
  "  }"
  "  native.clock.missing = missing;"
  "})";
void SRInstallPlatformBindings(JSValue *native) {
  JSValue *there = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  there[@"ax"] = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  there[@"ui"] = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  SRMacInstallAX(there[@"ax"]);
  SRMacInstallUI(there[@"ui"]);
  [[native.context evaluateScript:kNative] callWithArguments:@[ native, there ]];
}
void SRPreloadAccessibility(void) {}
void SRLifecycleScriptStarted(void) {}
void SRLifecycleScriptEnded(void) {}
void SRCancelTouches(void) {}

static void Quit(void) {
  // not the main queue: a modal panel in one of its blocks holds it up
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
    sr_app_state_msg_t ending = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof ending, .msgh_remote_port = gHost,
                                         .msgh_id = SR_MSG_APP_STATE }, .state = SR_APP_ENDING };
    mach_msg(&ending.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof ending, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
    [NSApp terminate:nil];
  });
  CFRunLoopWakeUp(CFRunLoopGetMain());
}
BOOL SRHandleMessage(mach_msg_header_t *h) {
  if (h->msgh_id == SR_MSG_APP_TERMINATE) {
    Quit();
    return YES;
  }
  if (h->msgh_id == SR_MSG_PICTURE && MACH_PORT_VALID(h->msgh_remote_port)) {
    SRMacPicture(h->msgh_remote_port);
    return YES;
  }
  return NO;
}

void SRMacServe(mach_port_t host) {
  gHost = host;
  // Nobody could see or quit it without SkyRoom.
  static dispatch_source_t gone;
  gone = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_SEND, host, DISPATCH_MACH_SEND_DEAD, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
  dispatch_source_set_event_handler(gone, ^{
    Quit();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      SRMacEnd(@"SkyRoom has gone");
    });
  });
  dispatch_resume(gone);
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    SRMacWake();
  }];
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    dispatch_async(dispatch_get_main_queue(), ^{   // after what the app does then
      SRScriptServe(host);
    });
  }];
}
