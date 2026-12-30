// runningboardd.dylib — loaded into the runningboardd beside an app's SpringBoard (docs/springboard.md), which has simns
// run the system's apps and the app's extensions: they get the app's environment, xpcservices.dylib and app.dylib, and an
// extension its data container.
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
  NSSet *own = [NSSet setWithArray:@[ @"HOME", @"CFFIXED_USER_HOME", @"TMPDIR", @"XPC_SERVICE_NAME", @"SKYROOM_HANDSHAKE", @"DYLD_INSERT_LIBRARIES" ]];
  [NSProcessInfo.processInfo.environment enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
    if (![own containsObject:name] && !xpc_dictionary_get_string(environment, name.UTF8String)) {
      xpc_dictionary_set_string(environment, name.UTF8String, value.UTF8String);
    }
  }];
  xpc_dictionary_set_string(environment, "SKYROOM_ROLE", SRRoleName(role));
  Dl_info me;
  dladdr((void *)SetEnvironment, &me);
  NSString *libraries = @(me.dli_fname).stringByDeletingLastPathComponent;
  xpc_dictionary_set_string(environment, "DYLD_INSERT_LIBRARIES",
                            [NSString stringWithFormat:@"%@/xpcservices.dylib:%@/app.dylib", libraries, libraries].fileSystemRepresentation);
}

// iOS 26 starts an extension without its container, so with the home of the device, which all profiles share.
static void SetContainer(xpc_object_t job, const char *program) {
  NSDictionary *app = [NSDictionary dictionaryWithContentsOfFile:@(getenv("SKYROOM_SHELL_APP") ?: "")];
  NSString *bundle = @(program ?: "").stringByDeletingLastPathComponent;
  for (NSDictionary *extension in [app[@"_LSBundlePlugins"] allValues]) {
    if ([extension[@"Path"] isEqualToString:bundle]) {
      xpc_dictionary_set_string(job, "_SandboxContainer", [extension[@"Container"] fileSystemRepresentation]);
    }
  }
}

static int my_launch_job_routine(uint64_t routine, xpc_object_t request, xpc_object_t *reply) {
  xpc_object_t app = xpc_dictionary_get_dictionary(request, "plist");
  xpc_object_t overlay = xpc_dictionary_get_dictionary(request, "overlay");
  xpc_object_t extension = overlay ? xpc_dictionary_get_dictionary(overlay, "XPCService") : NULL;
  if (extension) {
    SetContainer(extension, xpc_dictionary_get_string(request, "path"));
  }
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
