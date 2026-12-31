// content — the processes that draw in SpringBoard's windows, for a widget or a Live Activity: their touches and their
// accessibility elements.
//
// Who gets a touch besides the window under it is decided as backboardd does on a device. SpringBoard's system gestures
// see every one, and take it from everybody when they recognize it. A process that draws loses it to a scroll or a long
// press.
#import "springboard.h"
#import "hook.h"
#import <objc/runtime.h>
#include "hid/hid.h"
#include "script/bindings.h"
#include "spi.h"

@interface UIWindow (SRContent)
- (uint32_t)_contextId;
@end

NSString *const SRContentService = @"com.tabonx.skyroom.springboard.content";
static const CGFloat kSlop = 10;
static const NSTimeInterval kLongPress = 0.4;

// ---------- in SpringBoard
static NSMutableDictionary<NSNumber *, xpc_connection_t> *gPeers;   // by pid, on the main queue

typedef struct {
  pid_t pid;   // 0: nobody else's
  uint32_t context;
  CGPoint began, offset;
  int count;
} Touch;
static Touch gTouches[SRHID_SYSTEM_FINGER];

static void Send(int finger, int phase, CGPoint p) {
  Touch *t = &gTouches[finger];
  xpc_connection_t peer = gPeers[@(t->pid)];
  if (peer) {
    SRLinkAsk(peer, @"touch", @{ @"context": @(t->context), @"finger": @(finger), @"phase": @(phase), @"x": @(p.x + t->offset.x), @"y": @(p.y + t->offset.y) },
              ^(id value, NSString *error) {});
  }
  if (phase == SRHID_TOUCH_ENDED || phase == SRHID_TOUCH_CANCELLED) {
    t->pid = 0;
  }
}

static uint32_t GestureContext(void) {
  static UIWindow *window;
  for (UIWindow *w in window ? @[] : SRShellAllWindows()) {
    if ([w isKindOfClass:NSClassFromString(@"_UISystemGestureWindow")]) {
      window = w;
    }
  }
  return [window _contextId];
}

static void Take(void) {
  for (int finger = 0; finger < SRHID_SYSTEM_FINGER; finger++) {
    if (gTouches[finger].pid) {
      Send(finger, SRHID_TOUCH_CANCELLED, gTouches[finger].began);
    }
    SRHIDTouchFinger(finger, SRHID_TOUCH_CANCELLED, 0, 0);
  }
  SRShellAskApp(@"touches-taken", @{});
}

void SRContentTouch(NSDictionary *args) {
  int finger = [args[@"finger"] intValue], phase = [args[@"phase"] intValue];
  CGPoint p = CGPointMake([args[@"x"] doubleValue], [args[@"y"] doubleValue]);
  CGFloat scale = UIScreen.mainScreen.scale;   // the gestures' window is in pixels
  SRHIDTouchContext(GestureContext(), SRHID_SYSTEM_FINGER + finger, phase, p.x * scale, p.y * scale);
  if (phase == SRHID_TOUCH_BEGAN && ![args[@"own"] boolValue]) {
    return;
  }
  SRHIDTouchFinger(finger, phase, p.x, p.y);
  Touch *t = &gTouches[finger];
  if (phase == SRHID_TOUCH_BEGAN) {
    int count = t->count + 1;
    *t = (Touch){ .pid = [args[@"pid"] intValue], .context = [args[@"context"] unsignedIntValue], .began = p,
                  .offset = CGPointMake([args[@"ownX"] doubleValue] - p.x, [args[@"ownY"] doubleValue] - p.y), .count = count };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kLongPress * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (t->pid && t->count == count) {
        Send(finger, SRHID_TOUCH_CANCELLED, t->began);
      }
    });
  }
  if (t->pid) {
    BOOL scrolls = phase == SRHID_TOUCH_MOVED && hypot(p.x - t->began.x, p.y - t->began.y) > kSlop;
    Send(finger, scrolls ? SRHID_TOUCH_CANCELLED : phase, p);
  }
}

void SRContentServe(void) {
  Method cancel = SRMethod(object_getClass(NSClassFromString(@"_UISystemGestureManager")), NSSelectorFromString(@"_cancelTouchesWithIdentifiers:forDisplayWithIdentity:"), "v@:@@");
  if (cancel) {
    method_setImplementation(cancel, imp_implementationWithBlock(^(id self, NSArray *identifiers, id display) {
      Take();
    }));
  }
  gPeers = [NSMutableDictionary dictionary];
  xpc_connection_t listener = sr_xpc_create_mach_service(SRContentService.UTF8String, dispatch_get_main_queue(), 1 /* XPC_CONNECTION_MACH_SERVICE_LISTENER */);
  xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
    if (xpc_get_type(peer) != XPC_TYPE_CONNECTION) {
      return;
    }
    __block NSNumber *pid = nil;
    xpc_connection_set_target_queue(peer, dispatch_get_main_queue());
    xpc_connection_set_event_handler(peer, ^(xpc_object_t event) {
      BOOL ends = xpc_get_type(event) == XPC_TYPE_ERROR;
      pid = pid ?: ends ? nil : @(xpc_dictionary_get_int64(event, "pid"));
      if (pid) {
        gPeers[pid] = ends ? nil : peer;
      }
    });
    xpc_connection_activate(peer);
  });
  xpc_connection_activate(listener);
}

void SRContentElements(pid_t pid, uint32_t context, void (^found)(NSArray *)) {
  xpc_connection_t peer = gPeers[@(pid)];
  if (!peer) {
    found(nil);
    return;
  }
  SRLinkAsk(peer, @"elements", @{ @"context": @(context) }, ^(id value, NSString *error) {
    found(value);
  });
}

// ---------- in the process that draws
void SRContentProcessStart(void) {
  SRSystemOn(@"touch", ^(NSDictionary *args, SRSystemReply reply) {
    SRHIDTouchContext([args[@"context"] unsignedIntValue], [args[@"finger"] intValue], [args[@"phase"] intValue], [args[@"x"] floatValue], [args[@"y"] floatValue]);
    reply(nil, nil);
  });
  SRSystemOn(@"elements", ^(NSDictionary *args, SRSystemReply reply) {
    for (UIWindow *w in SRShellAllWindows()) {
      if (w._contextId == [args[@"context"] unsignedIntValue]) {
        reply(SRElementsOfWindow(w), nil);
        return;
      }
    }
    reply(nil, @"no such window");
  });
  static xpc_connection_t shell;
  shell = sr_xpc_create_mach_service(SRContentService.UTF8String, dispatch_get_main_queue(), 0);
  xpc_connection_set_event_handler(shell, ^(xpc_object_t event) {
    if (xpc_get_type(event) == XPC_TYPE_DICTIONARY) {
      SRLinkPerform(shell, event);
    }
  });
  xpc_connection_activate(shell);
  xpc_object_t me = xpc_dictionary_create(NULL, NULL, 0);
  xpc_dictionary_set_int64(me, "pid", getpid());
  xpc_connection_send_message(shell, me);
}
