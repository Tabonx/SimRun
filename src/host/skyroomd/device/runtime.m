// runtime.m — see runtime.h.
#import "runtime.h"
#import <AppKit/AppKit.h>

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
  if (sv[@"ProductName"] && ![sv[@"ProductName"] isEqual:@"iPhone OS"]) {
    return nil;
  }
  SRRuntime *r = [SRRuntime new];
  char real[PATH_MAX];
  r->_root = realpath(root.fileSystemRepresentation, real) ? @(real) : root;
  r->_version = sv[@"ProductVersion"];
  r->_build = [sv[@"ProductBuildVersion"] isKindOfClass:NSString.class] ? sv[@"ProductBuildVersion"] : @"";
  r->_name = [NSString stringWithFormat:@"iOS %@ (%@)", r->_version, r->_build];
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
  NSString *family = [caps[@"idiom"] isEqual:@"phone"] ? @"iPhone" : [caps[@"idiom"] isEqual:@"pad"] ? @"iPad" : nil;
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
  NSArray *displays = [caps[@"displays"] isKindOfClass:NSArray.class] ? caps[@"displays"] : nil;
  NSDictionary *display = [displays.firstObject isKindOfClass:NSDictionary.class] ? displays.firstObject : nil;
  d->_nativeWidth = (NSUInteger)Number(screen[@"main-screen-width"], 0);
  d->_nativeHeight = (NSUInteger)Number(screen[@"main-screen-height"], 0);
  d->_screenWidth = (NSUInteger)Number(display[@"canvasWidth"], d->_nativeWidth);
  d->_screenHeight = (NSUInteger)Number(display[@"canvasHeight"], d->_nativeHeight);
  d->_screenScale = Number(screen[@"main-screen-scale"], 0);
  d->_screenPitch = Number(screen[@"main-screen-pitch"], 0);
  d->_cornerRadius = Number(caps[@"DeviceCornerRadius"], 0);
  for (NSDictionary *other in displays) {
    if (other != display && [other isKindOfClass:NSDictionary.class] && [other[@"displayType"] isEqual:@"integrated"]) {
      d->_innerWidth = (NSUInteger)Number(other[@"width"], 0);
      d->_innerHeight = (NSUInteger)Number(other[@"height"], 0);
    }
  }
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
  v[@"SKYROOM_NATIVE_WIDTH"] = [NSString stringWithFormat:@"%lu", (unsigned long)_nativeWidth];
  v[@"SKYROOM_NATIVE_HEIGHT"] = [NSString stringWithFormat:@"%lu", (unsigned long)_nativeHeight];
  v[@"SIMULATOR_MAINSCREEN_SCALE"] = [NSString stringWithFormat:@"%f", _screenScale];
  v[@"SIMULATOR_MAINSCREEN_PITCH"] = [NSString stringWithFormat:@"%f", _screenPitch > 0 ? _screenPitch : 460];
  if (_innerWidth && _innerHeight) {
    v[@"SKYROOM_INNER_WIDTH"] = [NSString stringWithFormat:@"%lu", (unsigned long)_innerWidth];
    v[@"SKYROOM_INNER_HEIGHT"] = [NSString stringWithFormat:@"%lu", (unsigned long)_innerHeight];
  }
  return v;
}

@end

static NSString *const kRuntimeKey = @"SRRuntimeBuild";

@implementation SREnvironment (Runtimes)

// The available iOS runtimes as CoreSimulator knows them, wherever they are mounted (disk images under
// CoreSimulator/Volumes, cryptexes under /private/var/run/com.apple.security.cryptexd/mnt, bundles in
// CoreSimulator/Profiles): { root: [supported device types' bundle paths] }; nil if simctl can't be run or doesn't
// answer within 5 s. `developerDir`, if given, is the DEVELOPER_DIR xcrun runs with.
static NSDictionary<NSString *, NSArray<NSString *> *> *SimctlRunning(NSString *developerDir) {
  NSTask *t = [NSTask new];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcrun"];
  t.arguments = @[ @"simctl", @"list", @"runtimes", @"--json" ];
  // a Mac process: none of the sim environment SkyRoom itself may have been started with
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
    if (![r isKindOfClass:NSDictionary.class] || ![r[@"platform"] isEqual:@"iOS"] || ![r[@"isAvailable"] boolValue]) {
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
      if ([v hasPrefix:@"iOS_"] || [v hasPrefix:@"com.apple.iPhoneOS.SimulatorRuntime"]) {
        [dirs addObject:[mounts stringByAppendingFormat:@"/%@/Library/Developer/CoreSimulator/Profiles/Runtimes", v]];
      }
    }
  }
  NSMutableArray *roots = [NSMutableArray array];
  for (NSString *dir in dirs) {
    for (NSString *r in [fm contentsOfDirectoryAtPath:dir error:nil]) {
      if ([r hasPrefix:@"iOS"] && [r.pathExtension isEqualToString:@"simruntime"]) {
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
  for (SRRuntime *r in [self installedRuntimes]) {
    if ([r.build isEqualToString:build]) {
      return r;
    }
  }
  return nil;
}
+ (SRRuntime *)runtimeMatching:(NSString *)spec {
  if (!spec.length) {
    return nil;
  }
  BOOL dir = NO;
  if ([NSFileManager.defaultManager fileExistsAtPath:spec isDirectory:&dir] && dir) {
    return [SRRuntime runtimeAtRoot:spec];
  }
  if ([spec caseInsensitiveCompare:@"iOS"] == NSOrderedSame) {
    return [self defaultRuntime];
  }
  for (SRRuntime *r in [self installedRuntimes]) {   // newest first
    if ([r.build caseInsensitiveCompare:spec] == NSOrderedSame || [r.name caseInsensitiveCompare:spec] == NSOrderedSame ||
        [r.version isEqualToString:spec] || [[@"iOS " stringByAppendingString:r.version] caseInsensitiveCompare:spec] == NSOrderedSame) {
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
  SRDeviceType *d = [self deviceTypeWithIdentifier:NSProcessInfo.processInfo.environment[@"SKYROOM_DEVICE"] runtime:runtime];
  if (d) {
    return d;
  }
  NSArray<SRDeviceType *> *types = [self deviceTypesForRuntime:runtime];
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
  NSString *o = NSProcessInfo.processInfo.environment[@"SKYROOM_RUNTIME_ROOT"];
  return o.length ? [SRRuntime runtimeAtRoot:o].root ?: o : [self chosenRuntimeRoot];
}
+ (NSString *)chosenRuntimeRoot {
  static NSString *root;
  static NSSet<NSString *> *mounted;   // when it was chosen: macOS mounts and unmounts runtimes while SkyRoom runs
  static CFAbsoluteTime changed;       // CoreSimulator knows a new one a moment later
  NSSet *now = [NSSet setWithArray:ScannedRuntimeRoots()];
  @synchronized(self) {
    BOOL same = [now isEqualToSet:mounted];
    if (!same) {
      mounted = now;
      changed = CFAbsoluteTimeGetCurrent();
    }
    if (!same || CFAbsoluteTimeGetCurrent() - changed < 10) {
      if (!same || ![now isEqualToSet:[NSSet setWithArray:[[self installedRuntimes] valueForKey:@"root"]]]) {
        [self reloadInstalledRuntimes];
      }
      NSString *pref = [self preferredRuntimeBuild];
      root = (pref ? [self installedRuntimeWithBuild:pref] : nil).root ?: [self newestRuntime].root;
    }
    return root;
  }
}

+ (SRRuntime *)defaultRuntime {
  return [SRRuntime runtimeAtRoot:[self runtimeRoot]];
}
+ (SRRuntime *)usualRuntime {
  return [SRRuntime runtimeAtRoot:[self chosenRuntimeRoot]];
}

@end
