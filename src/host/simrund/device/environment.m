// environment.m — see environment.h.
#import "environment.h"
#import <AppKit/AppKit.h>
#include <mach-o/dyld.h>
#include <pwd.h>
#include <sys/sysctl.h>
#include "simrund_proto.h"

extern char **environ;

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
    NSRange nested = [path rangeOfString:@"/Contents/Helpers/SimRun.app" options:NSBackwardsSearch | NSAnchoredSearch];
    app = nested.length ? [NSBundle bundleWithPath:[path substringToIndex:nested.location]] : NSBundle.mainBundle;
  });
  return app;
}
NSString *SRAppID(void) {
  return SRAppBundle().bundleIdentifier ?: @"simrund";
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
static NSString *RealHome(void) {
  struct passwd *pw = getpwuid(getuid());
  return pw ? @(pw->pw_dir) : NSHomeDirectory();
}

SRPlatform const SRPlatformIOS = @"iOS";
SRPlatform const SRPlatformWatchOS = @"watchOS";

@interface SRRuntime ()
@property NSArray<NSString *> *deviceTypePaths;   // what simctl says it supports (bundle paths); nil if unknown
@end

@implementation SRRuntime
+ (instancetype)runtimeAtRoot:(NSString *)root {
  if (!root.length) {
    return nil;
  }
  NSDictionary *sv = [NSDictionary dictionaryWithContentsOfFile:[root stringByAppendingPathComponent:@"System/Library/CoreServices/SystemVersion.plist"]];
  if (![sv[@"ProductVersion"] isKindOfClass:NSString.class]) {
    return nil;
  }
  // a runtime without a ProductName is taken for iOS's, as before platforms
  SRPlatform platform = [sv[@"ProductName"] isEqual:@"Watch OS"] ? SRPlatformWatchOS
                      : !sv[@"ProductName"] || [sv[@"ProductName"] isEqual:@"iPhone OS"] ? SRPlatformIOS : nil;
  if (!platform) {
    return nil;
  }
  SRRuntime *r = [SRRuntime new];
  char real[PATH_MAX];
  r->_root = realpath(root.fileSystemRepresentation, real) ? @(real) : root;
  r->_version = sv[@"ProductVersion"];
  r->_platform = platform;
  r->_build = [sv[@"ProductBuildVersion"] isKindOfClass:NSString.class] ? sv[@"ProductBuildVersion"] : @"";
  r->_name = [NSString stringWithFormat:@"%@ %@ (%@)", platform, r->_version, r->_build];
  return r;
}
@end

static double Number(id v, double fallback) {
  return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : fallback;
}

@implementation SRDeviceType {
  NSDictionary<NSString *, NSString *> *_environment;   // profile.plist's
}
+ (instancetype)deviceTypeAtPath:(NSString *)bundlePath {
  NSString *res = [bundlePath stringByAppendingPathComponent:@"Contents/Resources"];
  NSString *capsPath = [res stringByAppendingPathComponent:@"capabilities.plist"];
  NSDictionary *caps = [NSDictionary dictionaryWithContentsOfFile:capsPath][@"capabilities"];
  NSDictionary *profile = [NSDictionary dictionaryWithContentsOfFile:[res stringByAppendingPathComponent:@"profile.plist"]];
  NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"Contents/Info.plist"]];
  if (![caps isKindOfClass:NSDictionary.class] || ![profile isKindOfClass:NSDictionary.class]) {
    return nil;
  }
  NSDictionary *screen = caps[@"ScreenDimensionsCapability"];
  NSString *family = [caps[@"idiom"] isEqual:@"phone"] ? @"iPhone" : [caps[@"idiom"] isEqual:@"pad"] ? @"iPad"
                   : [caps[@"idiom"] isEqual:@"watch"] ? @"Apple Watch" : nil;
  if (![screen isKindOfClass:NSDictionary.class] || !family) {
    return nil;
  }
  SRDeviceType *d = [SRDeviceType new];
  d->_bundlePath = bundlePath;
  d->_capabilitiesPath = capsPath;
  d->_family = family;
  d->_identifier = [info[@"CFBundleIdentifier"] isKindOfClass:NSString.class] ? info[@"CFBundleIdentifier"] : bundlePath.lastPathComponent;
  d->_name = [info[@"CFBundleName"] isKindOfClass:NSString.class] ? info[@"CFBundleName"] : bundlePath.lastPathComponent.stringByDeletingPathExtension;
  d->_modelIdentifier = [profile[@"modelIdentifier"] isKindOfClass:NSString.class] ? profile[@"modelIdentifier"] : nil;
  d->_productClass = [profile[@"productClass"] isKindOfClass:NSString.class] ? profile[@"productClass"] : nil;
  d->_minRuntimeVersion = [profile[@"minRuntimeVersion"] isKindOfClass:NSString.class] ? profile[@"minRuntimeVersion"] : @"0";
  // A mini draws a larger picture than its display has pixels, and is laid out for that.
  NSDictionary *display = [caps[@"displays"] isKindOfClass:NSArray.class] ? [caps[@"displays"] firstObject] : nil;
  display = [display isKindOfClass:NSDictionary.class] ? display : nil;
  d->_nativeWidth = (NSUInteger)Number(screen[@"main-screen-width"], 0);
  d->_nativeHeight = (NSUInteger)Number(screen[@"main-screen-height"], 0);
  d->_screenWidth = (NSUInteger)Number(display[@"canvasWidth"], d->_nativeWidth);
  d->_screenHeight = (NSUInteger)Number(display[@"canvasHeight"], d->_nativeHeight);
  d->_screenScale = Number(screen[@"main-screen-scale"], 0);
  d->_screenPitch = Number(screen[@"main-screen-pitch"], 0);
  d->_cornerRadius = Number(caps[@"DeviceCornerRadius"], 0);
  if (!d->_screenWidth || !d->_screenHeight || d->_screenScale <= 0) {
    return nil;
  }
  NSMutableDictionary *env = [NSMutableDictionary dictionary];
  NSDictionary *pe = [profile[@"environment"] isKindOfClass:NSDictionary.class] ? profile[@"environment"] : @{};
  [pe enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
    if ([k isKindOfClass:NSString.class] && [v isKindOfClass:NSString.class]) {
      env[k] = v;
    }
  }];
  d->_environment = env;
  return d;
}
- (NSDictionary<NSString *, NSString *> *)variables {
  NSMutableDictionary *v = [_environment mutableCopy];
  v[@"SIMULATOR_CAPABILITIES"] = _capabilitiesPath;
  if (_modelIdentifier) {
    v[@"SIMULATOR_MODEL_IDENTIFIER"] = _modelIdentifier;
  }
  if (_productClass) {
    v[@"SIMULATOR_PRODUCT_CLASS"] = _productClass;
  }
  v[@"SIMULATOR_MAINSCREEN_WIDTH"] = [NSString stringWithFormat:@"%lu", (unsigned long)_screenWidth];
  v[@"SIMULATOR_MAINSCREEN_HEIGHT"] = [NSString stringWithFormat:@"%lu", (unsigned long)_screenHeight];
  v[@"SIMRUN_NATIVE_WIDTH"] = [NSString stringWithFormat:@"%lu", (unsigned long)_nativeWidth];
  v[@"SIMRUN_NATIVE_HEIGHT"] = [NSString stringWithFormat:@"%lu", (unsigned long)_nativeHeight];
  v[@"SIMULATOR_MAINSCREEN_SCALE"] = [NSString stringWithFormat:@"%f", _screenScale];
  v[@"SIMULATOR_MAINSCREEN_PITCH"] = [NSString stringWithFormat:@"%f", _screenPitch > 0 ? _screenPitch : 460];
  return v;
}
@end

static NSString *const kRuntimeKey = @"SRRuntimeBuild";

@implementation SREnvironment

// The available iOS and watchOS runtimes as CoreSimulator knows them, wherever they are mounted (disk images under
// CoreSimulator/Volumes, cryptexes under /private/var/run/com.apple.security.cryptexd/mnt, bundles in
// CoreSimulator/Profiles): { root: [supported device types' bundle paths] }; nil if simctl can't be run or doesn't
// answer within 5 s. `developerDir`, if given, is the DEVELOPER_DIR xcrun runs with.
static NSDictionary<NSString *, NSArray<NSString *> *> *SimctlRunning(NSString *developerDir) {
  NSTask *t = [NSTask new];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcrun"];
  t.arguments = @[ @"simctl", @"list", @"runtimes", @"--json" ];
  // a Mac process: none of the sim environment SimRun itself may have been started with
  NSMutableDictionary *env = [NSMutableDictionary dictionary];
  [NSProcessInfo.processInfo.environment enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
    if (![k hasPrefix:@"DYLD_"] && ![k hasPrefix:@"SIMULATOR_"] && ![k hasPrefix:@"IPHONE_"] && ![@[ @"CFFIXED_USER_HOME", @"TMPDIR" ] containsObject:k]) {
      env[k] = v;
    }
  }];
  env[@"HOME"] = RealHome();
  if (developerDir) {
    env[@"DEVELOPER_DIR"] = developerDir;
  }
  t.environment = env;
  NSPipe *out = [NSPipe pipe];
  t.standardOutput = out;
  t.standardError = [NSFileHandle fileHandleWithNullDevice];
  dispatch_semaphore_t done = dispatch_semaphore_create(0), exited = dispatch_semaphore_create(0);
  t.terminationHandler = ^(NSTask *task) {
    dispatch_semaphore_signal(exited);
  };
  if (![t launchAndReturnError:nil]) {
    return nil;
  }
  __block NSData *data = nil;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    data = [out.fileHandleForReading readDataToEndOfFile];
    dispatch_semaphore_signal(done);
  });
  if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
    [t terminate];
    return nil;
  }
  dispatch_semaphore_wait(exited, DISPATCH_TIME_FOREVER);   // not -waitUntilExit, which runs the run loop: clients' requests with it
  if (t.terminationStatus != 0) {
    return nil;
  }
  NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  NSArray *list = [json isKindOfClass:NSDictionary.class] && [json[@"runtimes"] isKindOfClass:NSArray.class] ? json[@"runtimes"] : nil;
  if (!list) {
    return nil;
  }
  NSMutableDictionary *runtimes = [NSMutableDictionary dictionary];
  for (NSDictionary *r in list) {
    if (![r isKindOfClass:NSDictionary.class] || ![@[ SRPlatformIOS, SRPlatformWatchOS ] containsObject:r[@"platform"]] ||
        ![r[@"isAvailable"] boolValue]) {
      continue;
    }
    if (![r[@"runtimeRoot"] isKindOfClass:NSString.class]) {
      continue;
    }
    NSMutableArray *types = [NSMutableArray array];
    for (NSDictionary *d in [r[@"supportedDeviceTypes"] isKindOfClass:NSArray.class] ? r[@"supportedDeviceTypes"] : @[]) {
      if ([d isKindOfClass:NSDictionary.class] && [d[@"bundlePath"] isKindOfClass:NSString.class]) {
        [types addObject:d[@"bundlePath"]];
      }
    }
    runtimes[r[@"runtimeRoot"]] = types;
  }
  return runtimes;
}

// xcode-select may point at the Command Line Tools, which have no simctl: then try an installed Xcode instead.
static NSDictionary<NSString *, NSArray<NSString *> *> *SimctlRuntimes(void) {
  NSDictionary *runtimes = SimctlRunning(nil);
  if (runtimes || NSProcessInfo.processInfo.environment[@"DEVELOPER_DIR"].length) {
    return runtimes;
  }
  for (NSURL *xcode in [NSWorkspace.sharedWorkspace URLsForApplicationsWithBundleIdentifier:@"com.apple.dt.Xcode"]) {
    if ((runtimes = SimctlRunning([xcode.path stringByAppendingPathComponent:@"Contents/Developer"]))) {
      return runtimes;
    }
  }
  return nil;
}

// Without simctl: the places runtimes are mounted or installed.
static NSArray<NSString *> *ScannedRuntimeRoots(void) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSMutableArray<NSString *> *dirs = [NSMutableArray arrayWithObject:@"/Library/Developer/CoreSimulator/Profiles/Runtimes"];
  for (NSString *mounts in @[ @"/Library/Developer/CoreSimulator/Volumes", @"/private/var/run/com.apple.security.cryptexd/mnt" ]) {
    for (NSString *v in [fm contentsOfDirectoryAtPath:mounts error:nil]) {
      if ([v hasPrefix:@"iOS_"] || [v hasPrefix:@"com.apple.iPhoneOS.SimulatorRuntime"] || [v hasPrefix:@"watchOS_"] ||
          [v hasPrefix:@"com.apple.watchOS.SimulatorRuntime"]) {
        [dirs addObject:[mounts stringByAppendingFormat:@"/%@/Library/Developer/CoreSimulator/Profiles/Runtimes", v]];
      }
    }
  }
  NSMutableArray *roots = [NSMutableArray array];
  for (NSString *dir in dirs) {
    for (NSString *r in [fm contentsOfDirectoryAtPath:dir error:nil]) {
      if (([r hasPrefix:@"iOS"] || [r hasPrefix:@"watchOS"]) && [r.pathExtension isEqualToString:@"simruntime"]) {
        [roots addObject:[dir stringByAppendingFormat:@"/%@/Contents/Resources/RuntimeRoot", r]];
      }
    }
  }
  return roots;
}

static NSArray<SRRuntime *> *gRuntimes;
static CFAbsoluteTime gRuntimesTime;

static NSMutableDictionary<NSString *, SRDeviceType *> *gDeviceTypes;   // by bundle path

+ (void)reloadInstalledRuntimes {
  @synchronized(self) {
    gRuntimes = nil;
    gDeviceTypes = nil;
  }
}

+ (NSArray<SRRuntime *> *)installedRuntimes {
  return [self installedRuntimesForPlatform:SRPlatformIOS];
}
+ (NSArray<SRRuntime *> *)installedRuntimesForPlatform:(SRPlatform)platform {
  return [[self allInstalledRuntimes] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"platform == %@", platform]];
}
// Every platform's, newest first
+ (NSArray<SRRuntime *> *)allInstalledRuntimes {
  @synchronized(self) {
    if (gRuntimes && CFAbsoluteTimeGetCurrent() - gRuntimesTime < 30) {
      return gRuntimes;
    }
    NSDictionary<NSString *, NSArray<NSString *> *> *simctl = SimctlRuntimes();
    NSArray *roots = simctl ? simctl.allKeys : ScannedRuntimeRoots();
    NSMutableArray<SRRuntime *> *out = [NSMutableArray array];
    NSMutableSet *builds = [NSMutableSet set];
    for (NSString *root in roots) {
      SRRuntime *rt = [SRRuntime runtimeAtRoot:root];
      if (!rt || [builds containsObject:rt.build]) {
        continue;
      }
      rt.deviceTypePaths = simctl[root];
      [builds addObject:rt.build];
      [out addObject:rt];
    }
    [out sortUsingComparator:^NSComparisonResult(SRRuntime *a, SRRuntime *b) {
      NSComparisonResult c = [b.version compare:a.version options:NSNumericSearch];
      return c != NSOrderedSame ? c : [b.build compare:a.build options:NSNumericSearch];
    }];
    gRuntimes = out;
    gRuntimesTime = CFAbsoluteTimeGetCurrent();
    return out;
  }
}
+ (SRRuntime *)installedRuntimeWithBuild:(NSString *)build {
  for (SRRuntime *r in [self allInstalledRuntimes]) {
    if ([r.build isEqualToString:build]) {
      return r;
    }
  }
  return nil;
}
+ (SRRuntime *)runtimeMatching:(NSString *)spec {
  return [self runtimeMatching:spec platform:SRPlatformIOS];
}
+ (SRRuntime *)runtimeMatching:(NSString *)spec platform:(SRPlatform)platform {
  if (!spec.length) {
    return nil;
  }
  BOOL dir = NO;
  if ([NSFileManager.defaultManager fileExistsAtPath:spec isDirectory:&dir] && dir) {
    SRRuntime *r = [SRRuntime runtimeAtRoot:spec];
    return [r.platform isEqualToString:platform] ? r : nil;
  }
  if ([spec caseInsensitiveCompare:platform] == NSOrderedSame) {
    return [self defaultRuntimeForPlatform:platform];
  }
  for (SRRuntime *r in [self installedRuntimesForPlatform:platform]) {   // newest first
    if ([r.build caseInsensitiveCompare:spec] == NSOrderedSame || [r.name caseInsensitiveCompare:spec] == NSOrderedSame ||
        [r.version isEqualToString:spec] || [[NSString stringWithFormat:@"%@ %@", r.platform, r.version] caseInsensitiveCompare:spec] == NSOrderedSame) {
      return r;
    }
  }
  return nil;
}

// Without simctl: the installed device types whose runtime version range includes `version`.
static NSArray<NSString *> *ScannedDeviceTypePaths(NSString *version) {
  NSString *dir = @"/Library/Developer/CoreSimulator/Profiles/DeviceTypes";
  NSMutableArray *paths = [NSMutableArray array];
  for (NSString *d in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
    if (![d.pathExtension isEqualToString:@"simdevicetype"]) {
      continue;
    }
    NSString *path = [dir stringByAppendingPathComponent:d];
    NSDictionary *p = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Contents/Resources/profile.plist"]];
    NSString *min = [p[@"minRuntimeVersion"] isKindOfClass:NSString.class] ? p[@"minRuntimeVersion"] : @"0";
    NSString *max = [p[@"maxRuntimeVersion"] isKindOfClass:NSString.class] ? p[@"maxRuntimeVersion"] : nil;
    if ([min compare:version options:NSNumericSearch] == NSOrderedDescending) {
      continue;
    }
    if (max && [max compare:version options:NSNumericSearch] == NSOrderedAscending) {
      continue;
    }
    [paths addObject:path];
  }
  return paths;
}

+ (NSArray<SRDeviceType *> *)deviceTypesForRuntime:(SRRuntime *)runtime {
  if (!runtime) {
    return @[];
  }
  NSArray<NSString *> *paths = runtime.deviceTypePaths ?: [self installedRuntimeWithBuild:runtime.build].deviceTypePaths;
  BOOL scanned = !paths;
  if (scanned) {
    paths = ScannedDeviceTypePaths(runtime.version);
  }
  NSMutableArray<SRDeviceType *> *out = [NSMutableArray array];
  @synchronized(self) {
    if (!gDeviceTypes) {
      gDeviceTypes = [NSMutableDictionary dictionary];
    }
    for (NSString *path in paths) {
      SRDeviceType *d = gDeviceTypes[path] ?: [SRDeviceType deviceTypeAtPath:path];
      if (d) {
        gDeviceTypes[path] = d;
        [out addObject:d];
      }
    }
  }
  // simctl lists the newest first; a scan is in directory order
  if (scanned) {
    [out sortUsingComparator:^NSComparisonResult(SRDeviceType *a, SRDeviceType *b) {
      NSComparisonResult c = [b.minRuntimeVersion compare:a.minRuntimeVersion options:NSNumericSearch];
      return c != NSOrderedSame ? c : [a.name localizedStandardCompare:b.name];
    }];
  }
  NSPredicate *phone = [NSPredicate predicateWithFormat:@"family == 'iPhone'"];
  return [[out filteredArrayUsingPredicate:phone] arrayByAddingObjectsFromArray:
          [out filteredArrayUsingPredicate:[NSCompoundPredicate notPredicateWithSubpredicate:phone]]];
}

+ (SRDeviceType *)deviceTypeWithIdentifier:(NSString *)identifier runtime:(SRRuntime *)runtime {
  if (!identifier.length) {
    return nil;
  }
  for (SRDeviceType *d in [self deviceTypesForRuntime:runtime]) {
    if ([d.identifier isEqualToString:identifier] || [d.name isEqualToString:identifier]) {
      return d;
    }
  }
  return nil;
}

// The newest iPhone with a 6.3-inch Pro's screen; nil if none of `types` has it.
static SRDeviceType *UsualPhone(NSArray<SRDeviceType *> *types) {
  SRDeviceType *best = nil;
  for (SRDeviceType *t in types) {
    if (![t.family isEqualToString:@"iPhone"] || t.screenWidth != 1206 || t.screenHeight != 2622) {
      continue;
    }
    NSComparisonResult c = best ? [t.minRuntimeVersion compare:best.minRuntimeVersion options:NSNumericSearch] : NSOrderedDescending;
    if (c == NSOrderedDescending || (c == NSOrderedSame && [t.name hasSuffix:@" Pro"] && ![best.name hasSuffix:@" Pro"])) {
      best = t;
    }
  }
  return best;
}

+ (SRRuntime *)newestRuntime {
  for (SRRuntime *r in [self installedRuntimes]) {
    if (UsualPhone([self deviceTypesForRuntime:r])) {
      return r;
    }
  }
  return [self installedRuntimes].firstObject;
}

+ (SRDeviceType *)defaultDeviceTypeForRuntime:(SRRuntime *)runtime {
  SRDeviceType *d = [self deviceTypeWithIdentifier:NSProcessInfo.processInfo.environment[@"SIMRUN_DEVICE"] runtime:runtime];
  if (d) {
    return d;
  }
  NSArray<SRDeviceType *> *types = [self deviceTypesForRuntime:runtime];
  if ([runtime.platform isEqualToString:SRPlatformWatchOS]) {   // newest first
    for (SRDeviceType *t in types) {
      if ([t.family isEqualToString:@"Apple Watch"]) {
        return t;
      }
    }
    return types.firstObject;
  }
  SRDeviceType *best = UsualPhone(types);
  if (best) {
    return best;
  }
  for (SRDeviceType *t in types) {
    if ([t.family isEqualToString:@"iPhone"]) {
      return t;
    }
  }
  return types.firstObject;
}

+ (NSString *)preferredRuntimeBuild {
  NSString *b = [SRDefaults() stringForKey:kRuntimeKey];
  return b.length ? b : nil;
}
+ (void)setPreferredRuntimeBuild:(NSString *)build {
  if (build.length) {
    [SRDefaults() setObject:build forKey:kRuntimeKey];
  } else {
    [SRDefaults() removeObjectForKey:kRuntimeKey];
  }
}

+ (NSString *)runtimeRoot {
  static NSString *root;
  static NSSet<NSString *> *mounted;   // when it was chosen: macOS mounts and unmounts runtimes while SimRun runs
  static CFAbsoluteTime changed;       // CoreSimulator knows a new one a moment later
  NSString *o = NSProcessInfo.processInfo.environment[@"SIMRUN_RUNTIME_ROOT"];
  if (o.length) {
    return [SRRuntime runtimeAtRoot:o].root ?: o;
  }
  NSSet *now = [NSSet setWithArray:ScannedRuntimeRoots()];
  @synchronized(self) {
    BOOL same = [now isEqualToSet:mounted];
    if (!same) {
      mounted = now;
      changed = CFAbsoluteTimeGetCurrent();
    }
    if (!same || CFAbsoluteTimeGetCurrent() - changed < 10) {
      if (!same || ![now isEqualToSet:[NSSet setWithArray:[[self allInstalledRuntimes] valueForKey:@"root"]]]) {
        [self reloadInstalledRuntimes];
      }
      NSString *pref = [self preferredRuntimeBuild];
      root = (pref ? [self installedRuntimeWithBuild:pref] : nil).root ?: [self newestRuntime].root;
    }
    return root;
  }
}

+ (SRRuntime *)defaultRuntimeForPlatform:(SRPlatform)platform {
  if ([platform isEqualToString:SRPlatformIOS]) {
    return [SRRuntime runtimeAtRoot:[self runtimeRoot]];
  }
  NSString *o = [platform isEqualToString:SRPlatformWatchOS] ? NSProcessInfo.processInfo.environment[@"SIMRUN_WATCH_RUNTIME_ROOT"] : nil;
  SRRuntime *r = o.length ? [SRRuntime runtimeAtRoot:o] : nil;
  return [r.platform isEqualToString:platform] ? r : [self installedRuntimesForPlatform:platform].firstObject;
}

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

+ (NSString *)dataDirectory {
  return NSProcessInfo.processInfo.environment[@"SIMRUN_DATA"] ?: [RealHome() stringByAppendingFormat:@"/Library/Developer/%s/data", simrund_folder()];
}

+ (NSString *)deviceDataDirectoryForPlatform:(SRPlatform)platform {
  NSString *d = [self dataDirectory];
  return [platform isEqualToString:SRPlatformWatchOS] ? [d stringByAppendingPathComponent:@"Devices/AppleWatch"] : d;
}
+ (NSString *)deviceUDIDForPlatform:(SRPlatform)platform {
  return [platform isEqualToString:SRPlatformWatchOS] ? @"00000000-0000-0000-0000-00000000A7C4" : @"00000000-0000-0000-0000-000000000000";
}

// What is worked out once for every SimRun on the Mac: the folder that `variable` names, else one of the user's caches.
static NSString *Shared(NSString *variable, NSString *name) {
  NSString *dir = NSProcessInfo.processInfo.environment[variable]
      ?: [[RealHome() stringByAppendingPathComponent:@"Library/Caches/dev.simrun.SimRun"] stringByAppendingPathComponent:name];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  return dir;
}
+ (NSString *)launchServicesDirectory {
  return Shared(@"SIMRUN_LAUNCH_SERVICES", @"LaunchServices");
}
+ (NSString *)metricsDirectory {
  return Shared(@"SIMRUN_METRICS", @"DeviceMetrics");
}

+ (NSString *)shadersDirectory {
  return Shared(@"SIMRUN_SHADERS", @"Shaders");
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

+ (NSString *)watchAppsPath {
  return [[self dataDirectory] stringByAppendingPathComponent:@"Devices/WatchApps.plist"];
}

+ (NSString *)containerIdentifierForExecutable:(NSString *)executable {
  NSString *dir = executable.stringByDeletingLastPathComponent;
  NSString *ident = nil;
  if ([dir.pathExtension isEqualToString:@"app"]) {
    ident = [NSDictionary dictionaryWithContentsOfFile:[dir stringByAppendingPathComponent:@"Info.plist"]][@"CFBundleIdentifier"];
  }
  if (![ident isKindOfClass:NSString.class] || !ident.length) {
    ident = executable.lastPathComponent;
  }
  return [ident stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
}
+ (NSString *)normalizedProfile:(NSString *)name {
  return !name.length || [name isEqualToString:@"default"] ? nil : name;
}
+ (NSString *)profile:(NSString *)name of:(NSString *)identifier {
  NSString *kept = nil;
  if ((name = [self normalizedProfile:name])) {
    [[NSURL fileURLWithPath:[self containerPathForIdentifier:identifier profile:name]] getResourceValue:&kept forKey:NSURLNameKey error:nil];
  }
  return kept ?: name;
}
+ (BOOL)profile:(NSString *)a isProfile:(NSString *)b {
  a = [self normalizedProfile:a];
  b = [self normalizedProfile:b];
  return a && b ? [a caseInsensitiveCompare:b] == NSOrderedSame : a == b;
}
+ (NSString *)problemWithProfileName:(NSString *)name {
  if (!(name = [self normalizedProfile:name])) {
    return nil;
  }
  NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:
      @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._- "] invertedSet];
  if (name.length > 64 || [name rangeOfCharacterFromSet:bad].location != NSNotFound || [name hasPrefix:@"."] ||
      [name hasPrefix:@" "] || [name hasSuffix:@" "]) {
    return [NSString stringWithFormat:@"Invalid profile name \"%@\": use up to 64 letters, digits, spaces, '.', '_' and '-', "
                                       "not starting with '.' or a space", name];
  }
  return nil;
}
+ (NSString *)containerPathForIdentifier:(NSString *)identifier profile:(NSString *)profile {
  NSString *containers = [[self dataDirectory] stringByAppendingPathComponent:@"Containers/Data"];
  if ((profile = [self normalizedProfile:profile])) {
    return [[[containers stringByAppendingPathComponent:@"Profiles"] stringByAppendingPathComponent:identifier] stringByAppendingPathComponent:profile];
  }
  return [[containers stringByAppendingPathComponent:@"Application"] stringByAppendingPathComponent:identifier];
}
+ (NSString *)sharedDirectoryForIdentifier:(NSString *)identifier profile:(NSString *)profile platform:(SRPlatform)platform {
  if (![self normalizedProfile:profile]) {
    return [self deviceDataDirectoryForPlatform:platform];
  }
  return [[self containerPathForIdentifier:identifier profile:profile] stringByAppendingFormat:@"/Library/SimRun/Shared/%@", platform];
}
+ (NSString *)createContainerForIdentifier:(NSString *)identifier profile:(NSString *)profile {
  NSString *c = [self containerPathForIdentifier:identifier profile:profile];
  for (NSString *sub in @[ @"Documents", @"Library/Caches", @"Library/Preferences", @"tmp" ]) {
    [NSFileManager.defaultManager createDirectoryAtPath:[c stringByAppendingPathComponent:sub] withIntermediateDirectories:YES attributes:nil error:nil];
  }
  return c;
}

+ (NSArray<NSString *> *)containerIdentifiers {
  NSString *containers = [[self dataDirectory] stringByAppendingPathComponent:@"Containers/Data"];
  NSMutableSet *ids = [NSMutableSet set];
  for (NSString *sub in @[ @"Application", @"Profiles" ]) {
    for (NSString *d in [NSFileManager.defaultManager contentsOfDirectoryAtPath:[containers stringByAppendingPathComponent:sub] error:nil]) {
      if (![d hasPrefix:@"."]) {
        [ids addObject:d];
      }
    }
  }
  return [ids.allObjects sortedArrayUsingSelector:@selector(compare:)];
}
+ (NSArray<NSString *> *)profilesForIdentifier:(NSString *)identifier {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSMutableArray *out = [NSMutableArray array];
  BOOL dir = NO;
  if ([fm fileExistsAtPath:[self containerPathForIdentifier:identifier profile:nil] isDirectory:&dir] && dir) {
    [out addObject:@"default"];
  }
  NSString *profiles = [[[self dataDirectory] stringByAppendingPathComponent:@"Containers/Data/Profiles"] stringByAppendingPathComponent:identifier];
  for (NSString *p in [[fm contentsOfDirectoryAtPath:profiles error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
    if (![p hasPrefix:@"."] && [fm fileExistsAtPath:[profiles stringByAppendingPathComponent:p] isDirectory:&dir] && dir) {
      [out addObject:p];
    }
  }
  return out;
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
  NSString *D = [self deviceDataDirectoryForPlatform:runtime.platform ?: SRPlatformIOS];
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
    @"SIMULATOR_HOST_HOME": env[@"SIMRUN_HOST_HOME"] ?: RealHome(),
    @"SIMULATOR_ARCHS": @"arm64",
    @"SIMULATOR_DEVICE_NAME": @"SimRun",
    // no device type: SimFramebuffer's default display, and no capabilities (MobileGestalt's defaults)
    @"SIMULATOR_MAINSCREEN_WIDTH": @"1206", @"SIMULATOR_MAINSCREEN_HEIGHT": @"2622",
    @"SIMULATOR_MAINSCREEN_SCALE": @"3.000000", @"SIMULATOR_MAINSCREEN_PITCH": @"460.000000",
    @"SIMULATOR_UDID": [self deviceUDIDForPlatform:runtime.platform ?: SRPlatformIOS], @"SIMULATOR_LEGACY_ASSET_SUFFIX": @"iphone",
    @"SIMULATOR_BOOT_TIME": [NSString stringWithFormat:@"%ld", (long)time(NULL)],
    @"XPC_FLAGS": @"0x0", @"LS_ENABLE_BUNDLE_LOCALIZATION_CACHING": @"1",
    // for wcd.dylib (in the WatchConnectivity daemon): apps' containers and the watch apps SimRun knows
    @"SIMRUN_APP_CONTAINERS": [[self dataDirectory] stringByAppendingPathComponent:@"Containers/Data/Application"],
    @"SIMRUN_WATCH_APPS": [self watchAppsPath],
    @"SIMRUN_METRICS": [self metricsDirectory], @"SIMRUN_LAUNCH_SERVICES": [self launchServicesDirectory],
    @"SIMRUN_SHADERS": [self shadersDirectoryForRuntime:runtime],
  } mutableCopy];
  [vars addEntriesFromDictionary:device.variables];
  for (NSArray *o in @[ @[ @"SIMRUN_W", @"SIMULATOR_MAINSCREEN_WIDTH" ], @[ @"SIMRUN_H", @"SIMULATOR_MAINSCREEN_HEIGHT" ],
                        @[ @"SIMRUN_SCALE", @"SIMULATOR_MAINSCREEN_SCALE" ] ]) {
    if ([env[o[0]] length]) {
      vars[o[1]] = env[o[0]];
    }
  }
  [vars addEntriesFromDictionary:[self runtimeVariablesForRoot:R]];
  return vars;
}

+ (NSString *)hostInternationalSettings {
  // The Mac's language & region settings (app.dylib's locale module applies them in each app). Read from the plist: when SimRun runs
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

+ (NSString *)simnsPath {
  return [self simnsPathForPlatform:SRPlatformIOS];
}
+ (NSString *)simnsPathForPlatform:(SRPlatform)platform {
  // Keep the Simulator-platform helper with the Simulator payload. Contents/Helpers
  // is treated as nested macOS code by Gatekeeper, but Apple does not issue a macOS
  // notarization ticket for this iOS Simulator executable.
  if (InAppBundle() || [platform isEqualToString:SRPlatformWatchOS]) {
    return [[self libraryDirectoryForPlatform:platform] stringByAppendingPathComponent:@"simns"];
  }
  return [ExecutableDir() stringByAppendingPathComponent:@"simns"];
}
+ (NSString *)libraryDirectory {
  return [self libraryDirectoryForPlatform:SRPlatformIOS];
}
+ (NSString *)libraryDirectoryForPlatform:(SRPlatform)platform {
  NSString *lib = InAppBundle() ? [SRAppBundle().resourcePath stringByAppendingPathComponent:@"lib"]
                                : [[ExecutableDir() stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"lib"];
  return [platform isEqualToString:SRPlatformWatchOS] ? [lib stringByAppendingPathComponent:@"watchos"] : lib;
}
+ (NSString *)injectedLibraries {
  return [self injectedLibrariesWithExtra:NSProcessInfo.processInfo.environment[@"SIMAPP_EXTRA_INSERT"]];
}
+ (NSString *)injectedLibrariesWithExtra:(NSString *)extra {
  return [self injectedLibrariesForPlatform:SRPlatformIOS extra:extra];
}
+ (NSString *)injectedLibrariesForPlatform:(SRPlatform)platform extra:(NSString *)extra {
  NSString *d = [self libraryDirectoryForPlatform:platform];
  NSMutableArray *libs = [NSMutableArray array];
  for (NSString *n in @[ @"xpcservices.dylib", @"app.dylib" ]) {
    [libs addObject:[d stringByAppendingPathComponent:n]];
  }
  if (extra.length) {
    [libs addObject:extra];
  }
  return [libs componentsJoinedByString:@":"];
}
+ (NSString *)determinismLibraryForPlatform:(SRPlatform)platform environment:(NSArray<NSString *> *)env {
  for (NSString *kv in env) {
    if ([kv hasPrefix:@"CLOCK_RATE="] || [kv hasPrefix:@"CLOCK_DATE="] || [kv hasPrefix:@"RANDOM_SEED="]) {
      return [[self libraryDirectoryForPlatform:platform] stringByAppendingPathComponent:@"determinism.dylib"];
    }
  }
  return nil;
}
+ (NSString *)framebufferFramework {
  return [self framebufferFrameworkForPlatform:SRPlatformIOS];
}
+ (NSString *)framebufferFrameworkForPlatform:(SRPlatform)platform {
  return [[self libraryDirectoryForPlatform:platform] stringByAppendingPathComponent:@"SimFramebuffer"];
}
@end
