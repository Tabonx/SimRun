// system — app.dylib module: what iOS does to an app or for it, when `skyroom` or a script asks (docs/system.md).
//
//   system.m      this overview, the operations' registry, the app's launch actions
//   links.m       URLs and universal links into the app
//   lifecycle.m   foreground, background, lock, memory warning, termination; RunningBoard's assertions and suspension
//   notifications.m  local notifications and pushes: usernotificationsd's part and SpringBoard's
//   privacy.m     the app's permissions, as the user would change them in Settings
//   location.m    locationd, and where the device is
//   widgets.m     the app's widget extension, run to draw its timelines
//   intents.m     the app's App Intents, performed
//   tasks.m       background tasks, run on demand
//   conditions.m  what SkyRoom shows of the app's settings, permissions and state
//   icloud.m      the key-value store, and the account it is in
//   health.m      HealthKit without Health
//   viewservices.m  Safari's screens (SFSafariViewController, ASWebAuthenticationSession), run in the app
//   sharesheet.m  UIActivityViewController, drawn in the app, and Save to Files
//   services.m    the daemons' XPC services the others stand in for
//
// An operation runs in the app, on its main thread, and hands UIKit what SpringBoard would send. SkyRoom reaches it with a
// script (script/js/system.js), so a command and a script do the same thing.
//
// Env: SYSTEM_VERBOSE, SYSTEM_LAUNCH ({ name, args }: the operation the app is launched for).
#import <UIKit/UIKit.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#import "app.h"
#import "script/script.h"
#import "system/system.h"

extern int64_t sandbox_extension_consume(const char *token);
extern int sandbox_extension_release(int64_t handle);

int gSRSystemVerbose;

static NSMutableDictionary<NSString *, SRSystemOperation> *gOperations;

void SRSystemOn(NSString *name, SRSystemOperation operation) {
  if (!gOperations) {
    gOperations = [NSMutableDictionary dictionary];
  }
  gOperations[name] = operation;
}

void SRSystemPerform(NSString *name, NSDictionary *args, SRSystemReply reply) {
  SRSystemOperation operation = gOperations[name];
  if (!operation) {
    reply(nil, [NSString stringWithFormat:@"There is no system operation %@", name]);
    return;
  }
  NSMutableArray<NSNumber *> *reached = [NSMutableArray array];
  for (NSString *token in args[@"tokens"]) {   // the files it is about, for as long as it takes
    [reached addObject:@(sandbox_extension_consume(token.UTF8String))];
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    operation(args, ^(id value, NSString *error) {
      for (NSNumber *handle in reached) {
        sandbox_extension_release(handle.longLongValue);
      }
      reply(value, error);
    });
  });
}

// ---------------------------------------------------------------- launched for something
static NSMutableDictionary<NSString *, void (^)(NSDictionary *, SRSystemMade)> *gLaunches;
static NSString *gLaunchProblem;

void SRSystemOnLaunch(NSString *name, void (^make)(NSDictionary *args, SRSystemMade made)) {
  if (!gLaunches) {
    gLaunches = [NSMutableDictionary dictionary];
  }
  gLaunches[name] = make;
}

NSSet *SRSystemLaunchActions(void) {
  SRLifecycleSceneMade();
  const char *json = getenv("SYSTEM_LAUNCH");
  if (!json) {
    return nil;
  }
  NSDictionary *launch = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:NULL];
  unsetenv("SYSTEM_LAUNCH");
  void (^make)(NSDictionary *, SRSystemMade) = launch[@"name"] ? gLaunches[launch[@"name"]] : nil;
  if (!make) {
    gLaunchProblem = [NSString stringWithFormat:@"nothing launches an app for %@", launch[@"name"]];
    return nil;
  }
  __block id action = nil;
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  make(launch[@"args"] ?: @{}, ^(id a, NSString *error) {
    gLaunchProblem = error;
    action = a;
    dispatch_semaphore_signal(done);
  });
  dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  return action ? [NSSet setWithObject:action] : nil;
}

void SRInstallSystemBindings(JSValue *native) {
  native[@"openedURLs"] = ^JSValue *(void) {
    return SRToJS(SROpenedURLs());
  };
  native[@"system"] = ^(NSString *name, JSValue *args, JSValue *reply) {
    NSDictionary *a = [args toDictionary];
    // the reply comes from any thread; SRInScript is made here, while the script that calls is known
    __block id value = nil;
    __block NSString *error = nil;
    dispatch_block_t call = SRInScript(^{
      [reply callWithArguments:@[ value ?: NSNull.null, error ?: NSNull.null ]];
    });
    SRSystemPerform(name, [a isKindOfClass:NSDictionary.class] ? a : @{}, ^(id v, NSString *e) {
      dispatch_async(dispatch_get_main_queue(), ^{
        value = v;
        error = e;
        call();
      });
    });
  };
}

// ---------------------------------------------------------------- the app
// Simulator builds carry their entitlements in this section, for the linker's sake: their signature has none.
NSDictionary *SRAppEntitlements(void) {
  static NSDictionary *entitlements;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    unsigned long size = 0;
    const struct mach_header_64 *executable = NULL;
    for (uint32_t i = 0; i < _dyld_image_count() && !executable; i++) {
      if (_dyld_get_image_header(i)->filetype == MH_EXECUTE) {
        executable = (const struct mach_header_64 *)_dyld_get_image_header(i);
      }
    }
    uint8_t *p = executable ? getsectiondata(executable, "__TEXT", "__entitlements", &size) : NULL;
    NSData *data = p ? [NSData dataWithBytes:p length:size] : nil;
    id plist = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    entitlements = [plist isKindOfClass:NSDictionary.class] ? plist : @{};
  });
  return entitlements;
}

NSString *SRStateFile(NSString *name) {
  NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/SkyRoom"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  return [dir stringByAppendingPathComponent:name];
}

void SRSystemStart(void) {
  gSRSystemVerbose = getenv("SYSTEM_VERBOSE") != NULL;
  SRLifecycleStart();
  SRLinksStart();
  SRNotificationsStart();
  SRPrivacyStart();
  SRInstalledStart();
  SRIconsStart();
  SRLocationStart();
  SRWidgetsStart();
  SRIntentsStart();
  SRTasksStart();
  SRStoreStart();
  SRiCloudStart();
  SRMediaStart();
  SRHealthStart();
  SRViewServicesStart();
  SRShareSheetStart();
  SRSystemOn(@"launched", ^(NSDictionary *args, SRSystemReply reply) {   // what the app was launched for has failed, or not
    reply(nil, gLaunchProblem);
  });
}
