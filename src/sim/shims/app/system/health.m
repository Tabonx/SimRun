// health — there is no Health here (docs/system.md): healthd works, but the sheet that asks for the permission is an app that
// SpringBoard would host. HealthKit says so as on a device without it, for each of an app's requests.
#import <Foundation/Foundation.h>
#include <mach-o/dyld.h>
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

// What an app's request gets in place of the error that there is no healthd.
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

// HealthKit is often loaded by the app's first use. Its classes may be registered only after the callback.
static void ImageLoaded(const struct mach_header *header, intptr_t slide) {
  Class store = objc_getClass("HKHealthStore"), connection = objc_getClass("_HKXPCConnection");
  static dispatch_once_t once;
  if (!store || !connection) {
    return;
  }
  dispatch_once(&once, ^{
    SRReplace(object_getClass(store), @selector(isHealthDataAvailable), ^BOOL(Class self) {
      Tell();
      return NO;
    });
    HookProxy(connection, @selector(remoteObjectProxyWithErrorHandler:));
    HookProxy(connection, @selector(synchronousRemoteObjectProxyWithErrorHandler:));
  });
}

void SRHealthStart(void) {
  _dyld_register_func_for_add_image(ImageLoaded);
}
