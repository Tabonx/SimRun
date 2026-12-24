// sharingd.dylib — loaded into sharingd, which fills in the apps' share sheets (docs/system.md).
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <unistd.h>

static void Replace(Class class, const char *selector, id block) {
  Method m = class_getInstanceMethod(class, sel_registerName(selector));
  if (m) {
    method_setImplementation(m, imp_implementationWithBlock(block));
  } else {
    fprintf(stderr, "[sharingd.dylib] no %s %s in this runtime\n", class_getName(class), selector);
  }
}

__attribute__((constructor)) static void Init(void) {
  // It looks for other apps' extensions once the device's data is migrated, and again as soon as that fails, which it
  // does without LaunchServices. So the migration never ends.
  dlopen("/System/Library/PrivateFrameworks/DataMigration.framework/DataMigration", RTLD_NOW);
  Replace(objc_getClass("DMClientAPIController"), "_migrateWithConnection:checkNecessity:lastRelevantPlugin:testMigrationInfrastructureOnly:", ^BOOL(id controller) {
    while (YES) {
      pause();
    }
  });
  // UIScreen asks for the displays, and QuartzCore looks for a render server for 5 s. Only apps have one.
  for (NSString *displays in @[ @"displays", @"mainDisplay" ]) {
    Replace(object_getClass(objc_getClass("CADisplay")), displays.UTF8String, ^id(id class) {
      return nil;
    });
  }
}
