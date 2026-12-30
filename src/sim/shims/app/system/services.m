// services — the system's daemons that SkyRoom stands in for: an XPC connection the app makes to one of them by its Mach
// service name is connected to an object in this process instead. The framework in front of it doesn't notice: messages
// are still encoded, checked and answered as they would be across processes.
#import <Foundation/Foundation.h>
#import "hook.h"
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
static id (*gOrigInitWithMachService)(id, SEL, NSString *, NSXPCConnectionOptions);

NSXPCConnection *SRServiceConnection(NSString *service) {
  SEL init = @selector(initWithMachServiceName:options:);
  id (*original)(id, SEL, NSString *, NSXPCConnectionOptions) = gOrigInitWithMachService;
  if (!original) {
    original = (void *)class_getMethodImplementation(NSXPCConnection.class, init);
  }
  return original([NSXPCConnection alloc], init, service, 0);
}

void SRStandInFor(NSString *service, void (^accept)(NSXPCConnection *connection)) {
  static NSMutableArray *delegates;   // a listener doesn't keep its own
  if (!gListeners) {
    gListeners = [NSMutableDictionary dictionary];
    delegates = [NSMutableArray array];
    SEL init = @selector(initWithMachServiceName:options:);
    SRInstall(NSXPCConnection.class, init, SRSave(gOrigInitWithMachService), ^id(NSXPCConnection *connection, NSString *name, NSXPCConnectionOptions options) {
      NSXPCListener *listener = name ? gListeners[name] : nil;
      if (listener) {
        SYSVLOG("%s: SkyRoom's", name.UTF8String);
        return [connection initWithListenerEndpoint:listener.endpoint];
      }
      return gOrigInitWithMachService(connection, init, name, options);
    });
  }
  SRStandInDelegate *delegate = [SRStandInDelegate new];
  delegate.accept = accept;
  [delegates addObject:delegate];
  NSXPCListener *listener = [NSXPCListener anonymousListener];
  listener.delegate = delegate;
  [listener resume];
  gListeners[service] = listener;
}
