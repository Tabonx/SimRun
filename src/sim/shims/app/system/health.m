// health — there is no Health here (docs/system.md): SkyRoom doesn't run healthd, whose permission sheet is an app that
// SpringBoard would host. HealthKit tells the app so, as on a device without it.
#import <Foundation/Foundation.h>
#import "app.h"
#import "hook.h"
#import "system/system.h"

@interface NSError (SRHealth)
+ (NSError *)hk_healthDataUnavailableError;   // HKErrorHealthDataUnavailable
@end

static void Tell(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    fputs("[health] SkyRoom has no Health, unlike the Simulator: isHealthDataAvailable is NO, and requests fail with HKErrorHealthDataUnavailable\n", stderr);
  });
}

// What a request gets in place of the error that nothing answers.
static void HookProxy(Class connection, SEL proxy) {
  SRForward(connection, proxy, original, id (*)(id, SEL, void (^)(NSError *)), ^id(id self, void (^failed)(NSError *)) {
    return original(self, proxy, ^(NSError *error) {
      Tell();
      if (failed) {
        failed([NSError hk_healthDataUnavailableError]);
      }
    });
  });
}

void SRHealthStart(void) {
  SRWhenUsed("HKHealthStore", ^(Class store) {
    SRReplace(object_getClass(store), @selector(isHealthDataAvailable), ^BOOL(Class self) {
      Tell();
      return NO;
    });
  });
  SRWhenUsed("_HKXPCConnection", ^(Class connection) {
    HookProxy(connection, @selector(remoteObjectProxyWithErrorHandler:));
    HookProxy(connection, @selector(synchronousRemoteObjectProxyWithErrorHandler:));
  });
}
