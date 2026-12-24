// services — the system's daemons that SimRun stands in for: an XPC connection the app makes to one of them by its Mach
// service name is connected to an object in this process instead. The framework in front of it doesn't notice: messages
// are still encoded, checked and answered as they would be across processes.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

@interface SRStandInDelegate : NSObject <NSXPCListenerDelegate>
@property (copy) void (^accept)(NSXPCConnection *connection);
@end
@implementation SRStandInDelegate
- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
  self.accept(connection);
  [connection resume];
  return YES;
}
@end

static NSMutableDictionary<NSString *, NSXPCListener *> *gListeners;
static IMP gOrigInitWithMachService;

static id sr_initWithMachServiceName(NSXPCConnection *self, SEL _cmd, NSString *name, NSXPCConnectionOptions options) {
  NSXPCListener *listener = name ? gListeners[name] : nil;
  if (listener) {
    SYSVLOG("%s: SimRun's", name.UTF8String);
    return [self initWithListenerEndpoint:listener.endpoint];
  }
  return ((id (*)(id, SEL, id, NSXPCConnectionOptions))gOrigInitWithMachService)(self, _cmd, name, options);
}

NSXPCConnection *SRServiceConnection(NSString *service) {
  SEL init = @selector(initWithMachServiceName:options:);
  IMP original = gOrigInitWithMachService ?: class_getMethodImplementation(NSXPCConnection.class, init);
  return ((id (*)(id, SEL, id, NSXPCConnectionOptions))original)([NSXPCConnection alloc], init, service, 0);
}

void SRStandInFor(NSString *service, void (^accept)(NSXPCConnection *connection)) {
  static NSMutableArray *delegates;   // a listener doesn't keep its own
  if (!gListeners) {
    gListeners = [NSMutableDictionary dictionary];
    delegates = [NSMutableArray array];
    Method m = class_getInstanceMethod(NSXPCConnection.class, @selector(initWithMachServiceName:options:));
    gOrigInitWithMachService = method_setImplementation(m, (IMP)sr_initWithMachServiceName);
  }
  SRStandInDelegate *delegate = [SRStandInDelegate new];
  delegate.accept = accept;
  [delegates addObject:delegate];
  NSXPCListener *listener = [NSXPCListener anonymousListener];
  listener.delegate = delegate;
  [listener resume];
  gListeners[service] = listener;
}
