#import "variables.h"
#import "containers.h"
#import "runtime.h"
#include <sys/sysctl.h>

extern char **environ;

@implementation SREnvironment (Variables)

// The runtimes since iOS 27 bring the cache of their libraries along. For older ones CoreSimulator builds it, again after an
// update of macOS: "<build of macOS>/com.apple.CoreSimulator.SimRuntime.iOS-26-5.23F77". Without one a process loads
// hundreds of libraries from their files.
static NSString *SharedCacheDirectory(NSString *root, NSString *runtimeBuild) {
  NSString *own = [root stringByAppendingPathComponent:@"System/Library/Caches/com.apple.dyld"];
  char build[32] = "";
  size_t size = sizeof build;
  if ([NSFileManager.defaultManager fileExistsAtPath:own] || sysctlbyname("kern.osversion", build, &size, NULL, 0)) {
    return own;
  }
  NSString *built = [@"/Library/Developer/CoreSimulator/Caches/dyld" stringByAppendingPathComponent:@(build)];
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:built error:nil]) {
    if ([name.pathExtension isEqualToString:runtimeBuild]) {
      return [built stringByAppendingPathComponent:name];
    }
  }
  return own;
}

+ (NSDictionary<NSString *, NSString *> *)runtimeVariablesForRoot:(NSString *)R {
  if (!R) {
    return @{};
  }
  SRRuntime *rt = [SRRuntime runtimeAtRoot:R];
  return @{
    @"DYLD_ROOT_PATH": R, @"IPHONE_SIMULATOR_ROOT": R, @"SIMULATOR_ROOT": R,
    @"DYLD_SHARED_CACHE_DIR": SharedCacheDirectory(R, rt.build),
    @"DYLD_FALLBACK_FRAMEWORK_PATH": [R stringByAppendingPathComponent:@"System/Library/Frameworks"],
    @"DYLD_FALLBACK_LIBRARY_PATH": [R stringByAppendingPathComponent:@"usr/lib"],
    @"SIMULATOR_RUNTIME_VERSION": rt.version ?: @"", @"SIMULATOR_RUNTIME_BUILD_VERSION": rt.build ?: @"",
  };
}

+ (NSDictionary<NSString *, NSString *> *)simulatorVariablesForRoot:(NSString *)R {
  return [self simulatorVariablesForRoot:R deviceType:nil];
}
+ (NSDictionary<NSString *, NSString *> *)simulatorVariablesForRoot:(NSString *)R deviceType:(SRDeviceType *)device {
  NSDictionary *env = NSProcessInfo.processInfo.environment;
  if (!R) {
    return @{};
  }
  SRRuntime *runtime = [SRRuntime runtimeAtRoot:R];
  if (!device) {
    device = [self defaultDeviceTypeForRuntime:runtime];
  }
  NSString *D = [self dataDirectory];
  for (NSString *sub in @[ @"tmp", @"Library/Preferences", @"Documents" ]) {
    [NSFileManager.defaultManager createDirectoryAtPath:[D stringByAppendingPathComponent:sub] withIntermediateDirectories:YES attributes:nil error:nil];
  }
  // iOS 26 lays its tip on sliding to type over the first keyboard, and over the field above it.
  NSString *keyboard = [D stringByAppendingPathComponent:@"Library/Preferences/com.apple.keyboard.preferences.plist"];
  if (![NSFileManager.defaultManager fileExistsAtPath:keyboard]) {
    [@{ @"DidShowContinuousPathIntroduction": @YES } writeToFile:keyboard atomically:YES];
  }
  NSMutableDictionary *vars = [@{
    @"HOME": D, @"CFFIXED_USER_HOME": D, @"TMPDIR": [D stringByAppendingString:@"/tmp/"],
    @"IPHONE_SHARED_RESOURCES_DIRECTORY": D, @"SIMULATOR_SHARED_RESOURCES_DIRECTORY": D,
    @"SIMULATOR_HOST_HOME": env[@"SKYROOM_HOST_HOME"] ?: RealHome(),
    @"SIMULATOR_ARCHS": @"arm64",
    @"SIMULATOR_DEVICE_NAME": @"SkyRoom",
    // no device type: SimFramebuffer's default display, and no capabilities (MobileGestalt's defaults)
    @"SIMULATOR_MAINSCREEN_WIDTH": @"1206", @"SIMULATOR_MAINSCREEN_HEIGHT": @"2622",
    @"SIMULATOR_MAINSCREEN_SCALE": @"3.000000", @"SIMULATOR_MAINSCREEN_PITCH": @"460.000000",
    @"SIMULATOR_UDID": @"00000000-0000-0000-0000-000000000000", @"SIMULATOR_LEGACY_ASSET_SUFFIX": @"iphone",
    @"SIMULATOR_BOOT_TIME": [NSString stringWithFormat:@"%ld", (long)time(NULL)],
    @"XPC_FLAGS": @"0x0", @"LS_ENABLE_BUNDLE_LOCALIZATION_CACHING": @"1",
    @"SKYROOM_METRICS": [self metricsDirectory], @"SKYROOM_LAUNCH_SERVICES": [self launchServicesDirectory],
    @"SKYROOM_SHADERS": [self shadersDirectoryForRuntime:runtime],
    @"SKYROOM_MISFITS": [[self misfitsDirectory] stringByAppendingPathComponent:runtime.name],
  } mutableCopy];
  [vars addEntriesFromDictionary:device.variables];
  for (NSArray *o in @[ @[ @"SKYROOM_W", @"SIMULATOR_MAINSCREEN_WIDTH" ], @[ @"SKYROOM_H", @"SIMULATOR_MAINSCREEN_HEIGHT" ],
                        @[ @"SKYROOM_SCALE", @"SIMULATOR_MAINSCREEN_SCALE" ] ]) {
    if ([env[o[0]] length]) {
      vars[o[1]] = env[o[0]];
    }
  }
  [vars addEntriesFromDictionary:[self runtimeVariablesForRoot:R]];
  return vars;
}

+ (NSString *)hostInternationalSettings {
  // The Mac's language & region settings (app.dylib's locale module applies them in each app). Read from the plist: when SkyRoom runs
  // with a sim environment, HOME and CFFIXED_USER_HOME are the device's, and CFPreferences would read the device's instead.
  NSDictionary *g = [NSDictionary dictionaryWithContentsOfFile:[RealHome() stringByAppendingPathComponent:@"Library/Preferences/.GlobalPreferences.plist"]];
  if (!g) {
    return nil;
  }
  NSMutableDictionary *out = [NSMutableDictionary dictionary];
  for (NSString *k in @[ @"AppleLocale", @"AppleLanguages", @"AppleLanguagesSchemaVersion", @"AppleCollationOrder", @"AppleFirstWeekday",
                         @"AppleMeasurementUnits", @"AppleMetricUnits", @"AppleTemperatureUnit", @"AppleICUForce12HourTime",
                         @"AppleICUForce24HourTime", @"AppleICUDateFormatStrings", @"AppleICUTimeFormatStrings",
                         @"AppleICUNumberSymbols", @"AppleICUDateTimeSymbols" ]) {
    id v = g[k];
    out[k] = v && [NSJSONSerialization isValidJSONObject:@[ v ]] ? v : NSNull.null;   // null: not set on the Mac
  }
  NSData *d = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingSortedKeys error:NULL];
  return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
}

+ (NSArray<NSString *> *)processEnvironment {
  NSMutableArray *a = [NSMutableArray array];
  for (char **e = environ; *e; e++) {
    [a addObject:@(*e)];
  }
  return a;
}

+ (NSArray<NSString *> *)environment:(NSArray<NSString *> *)base withOverrides:(NSDictionary<NSString *, NSString *> *)overrides {
  NSMutableArray *out = [NSMutableArray array];
  for (NSString *kv in base) {
    NSRange eq = [kv rangeOfString:@"="];
    if (eq.location != NSNotFound && overrides[[kv substringToIndex:eq.location]]) {
      continue;
    }
    [out addObject:kv];
  }
  [overrides enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
    [out addObject:[NSString stringWithFormat:@"%@=%@", k, v]];
  }];
  return out;
}

@end
