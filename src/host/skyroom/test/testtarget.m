#import "testtarget.h"
#import <mach-o/loader.h>

@implementation TestTarget {
  NSData *_binary;
}

+ (NSString *)developerDirectory {
  static NSString *dir;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSTask *t = [NSTask new];
    NSPipe *out = [NSPipe pipe];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcode-select"];
    t.arguments = @[ @"-p" ];
    t.standardOutput = out;
    [t launchAndReturnError:nil];
    NSData *d = [out.fileHandleForReading readDataToEndOfFile];
    dir = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
  });
  return dir;
}
static NSString *Platform(BOOL mac) {
  return [TestTarget.developerDirectory stringByAppendingFormat:@"/Platforms/%@.platform/Developer", mac ? @"MacOSX" : @"iPhoneSimulator"];
}
static BOOL IsMac(NSString *bundle) {
  return [NSFileManager.defaultManager fileExistsAtPath:[bundle stringByAppendingPathComponent:@"Contents"]];
}
- (BOOL)isMac {
  return IsMac(self.bundle);
}
- (NSString *)platform {
  return Platform(self.isMac);
}

- (BOOL)isUITest {
  return self.app != nil;
}

- (NSData *)binary {
  NSString *path = [NSBundle bundleWithPath:self.bundle].executablePath;
  return _binary = _binary ?: (path ? [NSData dataWithContentsOfFile:path options:NSDataReadingMappedAlways error:nil] : nil) ?: NSData.data;
}
static BOOL Contains(NSData *binary, NSString *name, BOOL whole) {
  return binary.length && memmem(binary.bytes, binary.length, name.UTF8String, strlen(name.UTF8String) + whole);
}
- (BOOL)namesType:(NSString *)name {
  return Contains(self.binary, name, YES);
}
// Whether it loads only libraries of Apple's: tests in others run with its own. NO for a binary of several architectures or a broken one too.
static BOOL StandsAlone(NSData *binary) {
  const struct mach_header_64 *header = binary.bytes;
  if (binary.length < sizeof(*header) || header->magic != MH_MAGIC_64 || binary.length - sizeof(*header) < header->sizeofcmds) {
    return NO;
  }
  const char *at = (const char *)(header + 1), *end = at + header->sizeofcmds;
  for (uint32_t i = 0; i < header->ncmds; i++) {
    const struct dylib_command *command = (const void *)at;
    if (end - at < (long)sizeof(struct load_command) || command->cmdsize < sizeof(struct load_command) || end - at < command->cmdsize) {
      return NO;
    }
    if (command->cmd == LC_LOAD_DYLIB || command->cmd == LC_LOAD_WEAK_DYLIB || command->cmd == LC_REEXPORT_DYLIB || command->cmd == LC_LOAD_UPWARD_DYLIB) {
      NSString *library = @(at + command->dylib.name.offset);
      if ([library rangeOfString:@"^(/System/|/usr/lib/|@rpath/((XCTest|XCUIAutomation|Testing)\\.framework/|libXCTestSwiftSupport\\.dylib$))" options:NSRegularExpressionSearch].location) {
        return NO;
      }
    }
    at += command->cmdsize;
  }
  return at == end;
}
// A type's name is in the binary as it is written, also without symbols. That of a test outside of a suite may not be: it starts with a
// small letter. An app brings tests of its own libraries.
- (BOOL)surelyLacksSuite:(NSString *)name {
  return [name rangeOfString:@"^[A-Z][A-Za-z0-9_]*$" options:NSRegularExpressionSearch].location == 0 && (self.isUITest || ![self.host hasSuffix:@".app"]) &&
         StandsAlone(self.binary) && !Contains(self.binary, name, NO);
}

static NSString *ModuleName(NSString *bundle) {
  NSString *name = [NSBundle bundleWithPath:bundle].executablePath.lastPathComponent ?: bundle.lastPathComponent.stringByDeletingPathExtension;
  NSMutableString *module = [NSMutableString string];
  for (NSUInteger i = 0; i < name.length; i++) {
    unichar c = [name characterAtIndex:i];
    [module appendString:[NSCharacterSet.alphanumericCharacterSet characterIsMember:c] ? [NSString stringWithCharacters:&c length:1] : @"_"];
  }
  return module;
}

+ (TestTarget *)targetWithBundle:(NSString *)bundle host:(NSString *)host app:(NSString *)app {
  TestTarget *t = [TestTarget new];
  t.bundle = bundle;
  t.host = host;
  t.app = app;
  t.name = bundle.lastPathComponent.stringByDeletingPathExtension;
  t.module = ModuleName(bundle);
  NSString *products = (app ?: host).stringByDeletingLastPathComponent;
  if (![host hasSuffix:@".app"]) {
    products = bundle.stringByDeletingLastPathComponent;
  }
  t.environment = @{ @"DYLD_FRAMEWORK_PATH": [NSString stringWithFormat:@"%@:%@/PackageFrameworks", products, products],
                     @"DYLD_LIBRARY_PATH": products };
  return t;
}

// Xcode's UI test runner app: a copy of XCTRunner.app, with the tests in its PlugIns.
static BOOL IsRunner(NSString *app) {
  return [NSFileManager.defaultManager fileExistsAtPath:[app stringByAppendingPathComponent:@"Frameworks/XCUIAutomation.framework"]] ||
         [app hasSuffix:@"-Runner.app"];
}

+ (NSArray<TestTarget *> *)targetsAtPath:(NSString *)path app:(NSString *)app error:(NSString **)error {
  NSFileManager *fm = NSFileManager.defaultManager;
  if (![fm fileExistsAtPath:path]) {
    *error = [NSString stringWithFormat:@"there is no %@", path];
    return nil;
  }
  if ([path.pathExtension isEqualToString:@"xctestrun"]) {
    return [self targetsInTestRun:path error:error];
  }
  NSArray<NSString *> *bundles;
  NSString *host;
  if ([path.pathExtension isEqualToString:@"xctest"]) {
    NSString *plugins = path.stringByDeletingLastPathComponent;
    bundles = @[ path ];
    NSString *app = plugins.stringByDeletingLastPathComponent;
    app = [app.lastPathComponent isEqualToString:@"Contents"] ? app.stringByDeletingLastPathComponent : app;
    host = [plugins.lastPathComponent isEqualToString:@"PlugIns"] && [app hasSuffix:@".app"]
               ? app
               : [Platform(IsMac(path)) stringByAppendingPathComponent:@"Library/Xcode/Agents/xctest"];
  } else if ([path.pathExtension isEqualToString:@"app"]) {
    host = path;
    NSString *plugins = [path stringByAppendingPathComponent:IsMac(path) ? @"Contents/PlugIns" : @"PlugIns"];
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *f in [[fm contentsOfDirectoryAtPath:plugins error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
      if ([f hasSuffix:@".xctest"]) {
        [found addObject:[plugins stringByAppendingPathComponent:f]];
      }
    }
    bundles = found;
    if (!found.count) {
      *error = [NSString stringWithFormat:@"%@ has no test bundles in PlugIns; build it with xcodebuild build-for-testing", path.lastPathComponent];
      return nil;
    }
  } else {
    *error = @"skyroom test takes an .app, an .xctest bundle or an .xctestrun file. Run tests that aren't XCTest or Swift Testing with their own tool, such as `dotnet test`";
    return nil;
  }
  if (IsRunner(host) && !app) {
    *error = [NSString stringWithFormat:@"%@ runs UI tests: name the app they test with --app <App.app>, or run the .xctestrun file", host.lastPathComponent];
    return nil;
  }
  NSMutableArray *targets = [NSMutableArray array];
  for (NSString *b in bundles) {
    [targets addObject:[self targetWithBundle:b host:host app:IsRunner(host) ? app : nil]];
  }
  return targets;
}

// ---------------------------------------------------------------- .xctestrun
// Replaces the file's placeholders in a value, whatever it holds.
static id Expand(id value, NSDictionary<NSString *, NSString *> *placeholders) {
  if ([value isKindOfClass:NSString.class]) {
    NSString *s = value;
    for (NSString *k in placeholders) {
      s = [s stringByReplacingOccurrencesOfString:k withString:placeholders[k]];
    }
    return s;
  }
  if ([value isKindOfClass:NSArray.class]) {
    NSMutableArray *a = [NSMutableArray array];
    for (id v in value) {
      [a addObject:Expand(v, placeholders)];
    }
    return a;
  }
  if ([value isKindOfClass:NSDictionary.class]) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    for (id k in value) {
      d[k] = Expand(value[k], placeholders);
    }
    return d;
  }
  return value;
}

// Test plans name Swift Testing's tests in a tree: { suites: [{ name, suites, testFunctions }], testFunctions, xctestClasses }.
static void AddNames(NSDictionary *tree, NSString *path, NSMutableArray<NSString *> *names) {
  NSUInteger before = names.count;
  for (NSString *kind in @[ @"suites", @"xctestClasses" ]) {
    for (NSDictionary *suite in tree[kind]) {
      AddNames(suite, [path stringByAppendingPathComponent:suite[@"name"]], names);
    }
  }
  for (NSString *kind in @[ @"testFunctions", @"xctestMethods" ]) {
    for (NSString *test in tree[kind]) {
      [names addObject:[path stringByAppendingPathComponent:test]];
    }
  }
  if (names.count == before && path.length) {
    [names addObject:path];
  }
}

static NSArray<NSString *> *SelectedNames(NSArray<NSString *> *list, NSDictionary *tree) {
  if (!tree) {
    return list;
  }
  NSMutableArray *names = [NSMutableArray arrayWithArray:list ?: @[]];
  AddNames(tree, @"", names);
  return names;
}

+ (TestTarget *)targetWithEntry:(NSDictionary *)entry name:(NSString *)name root:(NSString *)root {
  NSMutableDictionary *p = [@{ @"__TESTROOT__": root, @"__PLATFORMS__": [self.developerDirectory stringByAppendingPathComponent:@"Platforms"],
                               @"__DEVELOPERUSRLIB__": [self.developerDirectory stringByAppendingPathComponent:@"usr/lib"],
                               @"__SHAREDFRAMEWORKS__": [self.developerDirectory.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"SharedFrameworks"] } mutableCopy];
  p[@"__TESTHOST__"] = Expand(entry[@"TestHostPath"], p);
  NSDictionary *e = Expand(entry, p);
  TestTarget *t = [TestTarget new];
  t.name = e[@"BlueprintName"] ?: name;
  t.bundle = e[@"TestBundlePath"];
  t.host = e[@"TestHostPath"];
  t.module = e[@"ProductModuleName"] ?: ModuleName(t.bundle);
  t.arguments = e[@"CommandLineArguments"];
  t.only = SelectedNames(e[@"OnlyTestIdentifiers"], e[@"OnlyTestingIdentifiers"]);
  t.skip = SelectedNames(e[@"SkipTestIdentifiers"], e[@"SkipTestingIdentifiers"]);
  if (e[@"OnlyTestingTags"] || e[@"SkipTestingTags"]) {
    fprintf(stderr, "skyroom: %s: the test plan selects tests by tags, which skyroom test doesn't. Select them with --only and --skip\n", t.name.UTF8String);
  }
  t.app = [e[@"IsUITestBundle"] boolValue] ? e[@"UITargetAppPath"] ?: @"" : nil;
  t.appArguments = e[@"UITargetAppCommandLineArguments"];
  t.appEnvironment = e[@"UITargetAppEnvironmentVariables"];
  t.products = e[@"DependentProductPaths"];
  NSMutableDictionary *env = [NSMutableDictionary dictionary];
  [env addEntriesFromDictionary:e[@"EnvironmentVariables"] ?: @{}];
  [env addEntriesFromDictionary:e[@"TestingEnvironmentVariables"] ?: @{}];
  t.environment = env;
  return t;
}

+ (NSArray<TestTarget *> *)targetsInTestRun:(NSString *)path error:(NSString **)error {
  NSDictionary *run = [NSDictionary dictionaryWithContentsOfFile:path];
  if (!run) {
    *error = [NSString stringWithFormat:@"%@ isn't a property list", path.lastPathComponent];
    return nil;
  }
  NSString *root = path.stringByDeletingLastPathComponent;
  NSMutableArray<TestTarget *> *targets = [NSMutableArray array];
  NSArray *configurations = run[@"TestConfigurations"];   // format 2, of test plans
  for (NSDictionary *c in configurations) {
    for (NSDictionary *entry in c[@"TestTargets"]) {
      TestTarget *t = [self targetWithEntry:entry name:entry[@"BlueprintName"] root:root];
      if (configurations.count > 1) {
        t.name = [NSString stringWithFormat:@"%@ (%@)", t.name, c[@"Name"]];
      }
      [targets addObject:t];
    }
  }
  if (!configurations) {
    for (NSString *key in [run.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
      if (![key isEqualToString:@"__xctestrun_metadata__"] && [run[key] isKindOfClass:NSDictionary.class]) {
        [targets addObject:[self targetWithEntry:run[key] name:key root:root]];
      }
    }
  }
  if (!targets.count) {
    *error = [NSString stringWithFormat:@"%@ has no test targets", path.lastPathComponent];
    return nil;
  }
  for (TestTarget *t in targets) {
    for (NSString *f in @[ t.bundle ?: @"its test bundle", t.host ?: @"its test host" ]) {
      if (![NSFileManager.defaultManager fileExistsAtPath:f]) {
        *error = [NSString stringWithFormat:@"%@ needs %@, which isn't there", t.name, f];
        return nil;
      }
    }
  }
  return targets;
}
@end
