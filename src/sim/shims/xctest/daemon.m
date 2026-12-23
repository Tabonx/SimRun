// daemon.m — testmanagerd's end of the test session, as the NSXPCConnection XCTRunnerDaemonSession talks to it through.
#import "xctest.h"
#import "spi.h"
#import <objc/runtime.h>

@interface SRDaemon : NSObject
@end

@implementation SRDaemon
- (void)_XCT_exchangeCapabilities:(id)capabilities reply:(void (^)(id))reply {
  reply([[NSClassFromString(@"XCTCapabilities") alloc] initWithDictionary:@{}]);
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
  Protocol *channel = objc_getProtocol("XCTMessagingChannel_RunnerToDaemon");
  struct objc_method_description d = protocol_getMethodDescription(channel, sel, YES, YES);
  return d.types ? [NSMethodSignature signatureWithObjCTypes:d.types] : [super methodSignatureForSelector:sel];
}
- (void)forwardInvocation:(NSInvocation *)inv {
  LOG("testmanagerd's %s isn't there", sel_getName(inv.selector));
}
@end

@interface SRDaemonConnectionStub : NSObject
@property(strong) id remoteObjectInterface, exportedInterface, exportedObject;
@property(copy) dispatch_block_t interruptionHandler, invalidationHandler;
@end

@implementation SRDaemonConnectionStub {
  SRDaemon *_daemon;
}
- (instancetype)init {
  if ((self = [super init])) {
    _daemon = [SRDaemon new];
  }
  return self;
}
- (id)remoteObjectProxy {
  return _daemon;
}
- (id)remoteObjectProxyWithErrorHandler:(void (^)(NSError *))handler {
  return _daemon;
}
- (id)synchronousRemoteObjectProxyWithErrorHandler:(void (^)(NSError *))handler {
  return _daemon;
}
- (void)resume {
}
- (void)suspend {
}
- (void)activate {
}
- (void)invalidate {
}
- (void)scheduleSendBarrierBlock:(dispatch_block_t)block {
  block();
}
@end

id SRDaemonConnection(void) {
  static id connection;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    connection = [SRDaemonConnectionStub new];
  });
  return connection;
}
