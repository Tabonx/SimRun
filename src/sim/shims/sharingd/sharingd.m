// sharingd.dylib — loaded into sharingd, which fills in the apps' share sheets (docs/system.md).
#import <Foundation/Foundation.h>
#import "../../common/hook.h"
#import <objc/runtime.h>
#include <dlfcn.h>
#include <unistd.h>

__attribute__((constructor)) static void Init(void) {
  // It looks for other apps' extensions once the device's data is migrated, and again as soon as that fails, which it
  // does without LaunchServices. So the migration never ends.
  dlopen("/System/Library/PrivateFrameworks/DataMigration.framework/DataMigration", RTLD_NOW);
  SRReplace(objc_getClass("DMClientAPIController"), sel_registerName("_migrateWithConnection:checkNecessity:lastRelevantPlugin:testMigrationInfrastructureOnly:"), ^BOOL(id controller) {
    while (YES) {
      pause();
    }
  });
  // UIScreen asks for the displays, and QuartzCore looks for a render server for 5 s. Only apps have one.
  for (NSString *displays in @[ @"displays", @"mainDisplay" ]) {
    SRReplace(object_getClass(objc_getClass("CADisplay")), NSSelectorFromString(displays), ^id(id class) {
      return nil;
    });
  }
}
