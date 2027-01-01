#import "mac.h"
#include "protocol.h"
#include "script/platform.h"
#include "script/script.h"

static mach_port_t gHost;

static NSString *const kNative = @"((native, there) => {"
  "  const missing = () => {"
  "    throw new Error('This works only in iOS apps so far. In a macOS app a script has no clock and no network');"
  "  };"
  "  there.network = { available: true, inFlight: () => false, router: ask => ask && missing() };"
  "  native.openedURLs = there.openedURLs;"
  "  for (const name of ['ax', 'network', 'settings', 'ui', 'web']) {"
  "    native[name] = new Proxy(missing, { get: (target, key) => there[name]?.[key] ?? missing });"
  "  }"
  "  native.clock.missing = missing;"
  "  native.system = (name, change, done) => name === 'layer' ? done(null, there.editLayer(change)) : missing();"
  "})";
void SRInstallPlatformBindings(JSValue *native) {
  JSValue *there = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  there[@"ax"] = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  there[@"ui"] = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  there[@"settings"] = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  SRMacInstallAX(there[@"ax"]);
  SRMacInstallMenus(there[@"ax"]);
  SRMacInstallUI(there[@"ui"]);
  SRMacInstallInput(there[@"ui"]);
  SRMacInstallSettings(there[@"settings"]);
  there[@"editLayer"] = ^id(JSValue *change) {   // skyroom inspect --set
    return SRInspectEdit([change toDictionary]) ?: NSNull.null;
  };
  SRInstallWebBindings(there, ^NSArray *{
    return [SRMacWindows() valueForKey:@"contentView"];
  });
  there[@"openedURLs"] = ^JSValue *(void) {
    NSMutableArray *opened = [NSMutableArray array];
    for (NSString *url in SRMacOpenedURLs()) {
      [opened addObject:@{ @"url": url, @"opened": @NO }];
    }
    return SRToJS(opened);
  };
  [[native.context evaluateScript:kNative] callWithArguments:@[ native, there ]];
}
void SRPreloadAccessibility(void) {}
void SRLifecycleScriptStarted(void) {}
void SRLifecycleScriptEnded(void) {}
void SRCancelTouches(void) {
  SRMacReleaseInput();
}
// Not the main queue: an app that opens an alert from a block or a task there holds it up until somebody answers.
void SRRunOnMain(double ms, dispatch_block_t block) {
  CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + MAX(ms, 0) / 1e3, 0, 0, 0, ^(CFRunLoopTimerRef t) {
    block();
  });
  CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
  CFRelease(timer);
}

void SRMacSend(int message, mach_port_t reply, NSDictionary *what) {
  NSData *d = [NSPropertyListSerialization dataWithPropertyList:what format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
  sr_script_msg_t m = sr_script_msg(message, gHost, MACH_MSG_TYPE_COPY_SEND, d.bytes, d.length);
  m.h.msgh_bits |= MACH_MSGH_BITS(0, reply ? MACH_MSG_TYPE_MAKE_SEND_ONCE : 0);
  m.h.msgh_local_port = reply;
  mach_msg(&m.h, MACH_SEND_MSG, sizeof m, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
}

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
  if (SRInspectHandle(h)) {
    return YES;
  }
  if (h->msgh_id == SR_MSG_PICTURE && MACH_PORT_VALID(h->msgh_remote_port)) {
    SRMacPicture(h->msgh_remote_port);
    return YES;
  }
  if (h->msgh_id == SR_MSG_WINDOWS && MACH_PORT_VALID(h->msgh_remote_port)) {
    SRMacSendWindows(h->msgh_remote_port);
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
