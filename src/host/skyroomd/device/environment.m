// environment.m — see environment.h.
#import "environment.h"
#import "runtime.h"
#import <Foundation/Foundation.h>
#include <mach-o/dyld.h>
#include <pwd.h>
#include "skyroomd_proto.h"

static NSString *ExecutableDir(void) {
  char buf[PATH_MAX];
  uint32_t n = sizeof buf;
  _NSGetExecutablePath(buf, &n);
  char real[PATH_MAX];
  if (!realpath(buf, real)) {
    strlcpy(real, buf, sizeof real);
  }
  return [@(real) stringByDeletingLastPathComponent];
}
NSBundle *SRAppBundle(void) {
  static NSBundle *app;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSString *path = NSBundle.mainBundle.bundlePath;
    NSRange nested = [path rangeOfString:@"/Contents/Helpers/SkyRoom.app" options:NSBackwardsSearch | NSAnchoredSearch];
    app = nested.length ? [NSBundle bundleWithPath:[path substringToIndex:nested.location]] : NSBundle.mainBundle;
  });
  return app;
}
NSString *SRAppID(void) {
  return SRAppBundle().bundleIdentifier ?: @"skyroomd";
}
NSUserDefaults *SRDefaults(void) {
  static NSUserDefaults *defaults;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    defaults = SRAppBundle() == NSBundle.mainBundle ? NSUserDefaults.standardUserDefaults : [[NSUserDefaults alloc] initWithSuiteName:SRAppID()];
  });
  return defaults;
}
static BOOL InAppBundle(void) {
  return [SRAppBundle().bundlePath.pathExtension isEqualToString:@"app"];
}
NSString *RealHome(void) {
  struct passwd *pw = getpwuid(getuid());
  return pw ? @(pw->pw_dir) : NSHomeDirectory();
}

@implementation SREnvironment

+ (NSString *)dataDirectory {
  char path[1024];
  skyroomd_data_path(path, sizeof path);
  return @(path);
}
+ (NSString *)misfitsDirectory {
  return [[self dataDirectory] stringByAppendingPathComponent:@"misfits"];
}
+ (NSArray<NSString *> *)misfitsIn:(NSString *)system {
  NSString *all = [NSString stringWithContentsOfFile:[self.misfitsDirectory stringByAppendingPathComponent:system] encoding:NSUTF8StringEncoding error:nil];
  NSArray *lines = [[all stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"] ?: @[];
  return [NSOrderedSet orderedSetWithArray:lines].array;   // two processes can tell one at once
}

// What is worked out once for every SkyRoom on the Mac: the folder that `variable` names, else one of the user's caches.
static NSString *Shared(NSString *variable, NSString *name) {
  NSString *dir = NSProcessInfo.processInfo.environment[variable]
      ?: [[RealHome() stringByAppendingPathComponent:@"Library/Caches/com.tabonx.skyroom"] stringByAppendingPathComponent:name];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  return dir;
}
+ (NSString *)launchServicesDirectory {
  return Shared(@"SKYROOM_LAUNCH_SERVICES", @"LaunchServices");
}
+ (NSString *)metricsDirectory {
  return Shared(@"SKYROOM_METRICS", @"DeviceMetrics");
}

+ (NSString *)shadersDirectory {
  return Shared(@"SKYROOM_SHADERS", @"Shaders");
}
+ (NSString *)shadersDirectoryForRuntime:(SRRuntime *)runtime {
  NSString *dir = [[self shadersDirectory] stringByAppendingPathComponent:runtime.build];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  return dir;
}

+ (NSString *)simboxPath {
  NSString *box = [NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"simbox"];
  return [NSFileManager.defaultManager isExecutableFileAtPath:box] ? box : [SRAppBundle().bundlePath stringByAppendingPathComponent:@"Contents/Helpers/simbox"];
}

+ (NSString *)simnsPath {
  // Keep the Simulator-platform helper with the Simulator payload. Contents/Helpers
  // is treated as nested macOS code by Gatekeeper, but Apple does not issue a macOS
  // notarization ticket for this iOS Simulator executable.
  if (InAppBundle()) {
    return [[self libraryDirectory] stringByAppendingPathComponent:@"simns"];
  }
  return [ExecutableDir() stringByAppendingPathComponent:@"simns"];
}
+ (NSString *)libraryDirectory {
  return InAppBundle() ? [SRAppBundle().resourcePath stringByAppendingPathComponent:@"lib"]
                        : [[ExecutableDir() stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"lib"];
}
+ (NSString *)injectedLibrariesWithExtra:(NSString *)extra {
  NSString *d = [self libraryDirectory];
  NSMutableArray *libs = [NSMutableArray array];
  for (NSString *n in @[ @"xpcservices.dylib", @"app.dylib" ]) {
    [libs addObject:[d stringByAppendingPathComponent:n]];
  }
  if (extra.length) {
    [libs addObject:extra];
  }
  return [libs componentsJoinedByString:@":"];
}
+ (NSString *)determinismLibraryForEnvironment:(NSArray<NSString *> *)env {
  for (NSString *kv in env) {
    if ([kv hasPrefix:@"CLOCK_RATE="] || [kv hasPrefix:@"CLOCK_DATE="] || [kv hasPrefix:@"RANDOM_SEED="]) {
      return [[self libraryDirectory] stringByAppendingPathComponent:@"determinism.dylib"];
    }
  }
  return nil;
}
+ (NSString *)framebufferFramework {
  return [[self libraryDirectory] stringByAppendingPathComponent:@"SimFramebuffer"];
}

@end
