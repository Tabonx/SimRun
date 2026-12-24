// runningboardd.dylib — loaded into the runningboardd beside an app's SpringBoard (docs/springboard.md), which has simns
// run the system's apps and the app's extensions: they get the app's environment, xpcservices.dylib and app.dylib.
#import "common.h"
#include <crt_externs.h>
#include <dlfcn.h>

extern int _launch_job_routine(uint64_t routine, xpc_object_t request, xpc_object_t *reply);

static void SetEnvironment(xpc_object_t job, SRRole role) {
  xpc_object_t environment = xpc_dictionary_get_dictionary(job, "EnvironmentVariables");
  if (!environment) {
    environment = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_value(job, "EnvironmentVariables", environment);
  }
  NSSet *own = [NSSet setWithArray:@[ @"HOME", @"CFFIXED_USER_HOME", @"TMPDIR", @"XPC_SERVICE_NAME", @"SIMRUN_HANDSHAKE", @"DYLD_INSERT_LIBRARIES" ]];
  [NSProcessInfo.processInfo.environment enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
    if (![own containsObject:name] && !xpc_dictionary_get_string(environment, name.UTF8String)) {
      xpc_dictionary_set_string(environment, name.UTF8String, value.UTF8String);
    }
  }];
  xpc_dictionary_set_string(environment, "SIMRUN_ROLE", SRRoleName(role));
  Dl_info me;
  dladdr((void *)SetEnvironment, &me);
  NSString *libraries = @(me.dli_fname).stringByDeletingLastPathComponent;
  xpc_dictionary_set_string(environment, "DYLD_INSERT_LIBRARIES",
                            [NSString stringWithFormat:@"%@/xpcservices.dylib:%@/app.dylib", libraries, libraries].fileSystemRepresentation);
}

static int my_launch_job_routine(uint64_t routine, xpc_object_t request, xpc_object_t *reply) {
  xpc_object_t app = xpc_dictionary_get_dictionary(request, "plist");
  xpc_object_t overlay = xpc_dictionary_get_dictionary(request, "overlay");
  xpc_object_t extension = overlay ? xpc_dictionary_get_dictionary(overlay, "XPCService") : NULL;
  if (app || extension) {
    SetEnvironment(app ?: extension, app ? SRRoleSystemApp : SRRoleAppExtension);
  }
  return _launch_job_routine(routine, request, reply);
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *n, *o;
} interposers[] = {
  { (const void *)my_launch_job_routine, (const void *)_launch_job_routine },
};
