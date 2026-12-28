// endpoint.m — the services of backboardd and SpringBoard that UIKit and ActivityKit connect to through BoardServices.
#import "app.h"
#import "backboard.h"
#import "hook.h"
#include <xpc/xpc.h>
#include "scenes/scenes.h"
#include "springboard/springboard.h"

static BOOL gVerbose;
#define LOG(fmt, ...) fprintf(stderr, "[scenes] " fmt "\n", ##__VA_ARGS__)
#define VLOG(fmt, ...) \
  do { \
    if (gVerbose) { \
      LOG(fmt, ##__VA_ARGS__); \
    } \
  } while (0)

// BKSHIDEventDeliveryManager / BKSHIDEventObserver (used by UIKit's key-window / event-deferring code during
// -makeKeyAndVisible) need a live BSServiceConnection to "com.apple.backboard.hid-services.xpc": a nil endpoint is a
// hard assert, and an invalidated connection makes BKSHIDEventObserver exit() ("backboardd must have unloaded").
// When the Mach service can't be resolved we hand out an endpoint for an in-process *anonymous* XPC listener that
// accepts connections and swallows every message ("sink").
static NSMutableArray *gSinkPeers;
static id SRSinkEndpoint(NSString *mach, NSString *service, NSString *instance) {
  static xpc_connection_t listener;
  static dispatch_queue_t q;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    gSinkPeers = [NSMutableArray array];
    q = dispatch_queue_create("dev.simrun.scenes.sink", DISPATCH_QUEUE_SERIAL);
    listener = xpc_connection_create(NULL, q); // anonymous listener, no launchd needed
    xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
      if (xpc_get_type(peer) != XPC_TYPE_CONNECTION) {
        return;
      }
      [gSinkPeers addObject:peer];
      xpc_connection_set_event_handler(peer, ^(xpc_object_t msg) {
        if (gVerbose) {
          char *d = xpc_copy_description(msg);
          LOG("sink <- %.300s", d);
          free(d);
        }
      });
      xpc_connection_resume(peer);
    });
    xpc_connection_resume(listener);
  });
  id e = class_createInstance(NSClassFromString(@"BSServiceConnectionEndpoint"), 0);
  SRSetIvar(e, "_service", service);
  SRSetIvar(e, "_instance", instance);
  id xpcEndpoint = (id)xpc_endpoint_create(listener);
  NSString *target = [@"sink:" stringByAppendingString:mach];
  Class X = NSClassFromString(@"BSXPCServiceConnectionEndpoint");
  if (X) {   // iOS 26+: the XPC endpoint lives in an underlying BSXPCServiceConnectionEndpoint
    id x = class_createInstance(X, 0);
    SRSetIvar(x, "_xpcEndpoint", xpcEndpoint);
    SRSetIvar(x, "_targetDescription", target);
    SRSetIvar(e, "_underlyingEndpoint", x);
  } else {   // iOS 18: on the endpoint itself
    SRSetIvar(e, "_endpoint", xpcEndpoint);
    SRSetIvar(e, "_targetDescription", target);
  }
  return e;
}
static IMP gOrigEndpointForMachName;
static id sr_endpointForMachName(id self, SEL _cmd, NSString *mach, NSString *service, NSString *instance) {
  if ([mach isEqualToString:@"com.apple.sessionservices"] && SRProcessRole() == SRRoleApp) {
    SRSpringBoardAwaitForActivities();
  }
  id e = ((id (*)(id, SEL, id, id, id))gOrigEndpointForMachName)(self, _cmd, mach, service, instance);
  if (!e && [mach isEqualToString:@"com.apple.backboard.hid-services.xpc"] && !getenv("SCENES_NO_SINK")) {
    VLOG("no %s: in-process sink endpoint for BS service %s", mach.UTF8String, service.UTF8String);
    e = SRSinkEndpoint(mach, service, instance);
  }
  return e;
}

void SRBackBoardEndpointStart(void) {
  gVerbose = getenv("SCENES_VERBOSE") != NULL;
  Method m = SRMethod(object_getClass(NSClassFromString(@"BSServiceConnectionEndpoint")), NSSelectorFromString(@"endpointForMachName:service:instance:"), "@@:@@@");
  if (m) {
    gOrigEndpointForMachName = method_setImplementation(m, (IMP)sr_endpointForMachName);
  }
}
