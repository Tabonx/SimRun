// mac.m — what is different for a run of a macOS app (server.h, docs/macos.md): it needs no runtime, device or simns, but a copy of the app,
// mac.dylib and a sandbox. Nothing here may start an app that could be seen or that has the user's data.
#import "server.h"
#import "apps/maccopy.h"

static NSString *Variable(NSDictionary *run, NSString *name) {
  return run[@"variables"][name] ?: SRValuesOf(run[@"env"], name).lastObject;
}

static NSArray<NSString *> *IOSOnly(NSDictionary *run) {
  NSDictionary<NSString *, NSString *> *fields = @{
    @"runtime": @"--runtime", @"device": @"--device", @"launch": @"--open-url",
    @"data": @"a saved state",
  }, *variables = @{
    @"SANDBOX": @"--sandbox", @"AUDIO_INPUT": @"--mic", @"CAMERA_INPUT": @"--camera",
    @"CLOCK_RATE": @"--clock", @"CLOCK_DATE": @"--date", @"RANDOM_SEED": @"--seed", @"NETWORK_RECORD": @"--record", @"NETWORK_REPLAY": @"--replay",
    @"NETWORK_CONDITIONS": @"--network",
  };
  NSMutableSet *found = [NSMutableSet set];
  for (NSString *field in fields) {
    [found addObjectsFromArray:run[field] ? @[ fields[field] ] : @[]];
  }
  for (NSString *name in variables) {
    [found addObjectsFromArray:Variable(run, name).length ? @[ [NSString stringWithFormat:@"%@ (%@)", variables[name], name] ] : @[]];
  }
  return [found.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

BOOL SRHasTests(NSDictionary *run) {
  return SRValuesOf(run[@"env"], @"SKYROOM_TEST").count > 0;
}

@implementation SRServer (Mac)
- (NSDictionary *)onlyForIOS:(NSString *)what app:(NSString *)app {
  return SRError(@"ios_only", @"%@ is a macOS app, and %@ works only with iOS apps so far. What works: build, run, reload, relaunch, quit, list, logs, "
                               "crash, profiles, state, set, pick, screenshot, inspect, capture, eval and test. reference/macos.md of the skill (skyroom skill path) has the ways around the rest", app, what);
}

- (NSString *)prepareMacRun:(SRRequest *)r request:(NSDictionary *)d {
  NSArray<NSString *> *unknown = IOSOnly(d);
  if (unknown.count) {
    NSDictionary *error = [self onlyForIOS:[unknown componentsJoinedByString:@", "] app:r.title];
    r.refusedWith = error[@"code"];
    return error[@"error"];
  }
  r.opening = SROpeningNone;
  NSMutableArray *libraries = [NSMutableArray arrayWithObject:[SREnvironment.libraryDirectory stringByAppendingPathComponent:@"mac.dylib"]];
  [libraries addObjectsFromArray:[SRString(d, @"insert") componentsSeparatedByString:@":"] ?: @[]];
  for (NSString *library in libraries) {
    if (![NSFileManager.defaultManager isReadableFileAtPath:library]) {
      return [NSString stringWithFormat:@"No such file: %@", library];
    }
  }
  BOOL tested = SRValuesOf(d[@"env"], @"SKYROOM_AUTOMATION_SUPPORT").count > 0;
  NSArray *forTests = SRHasTests(d) || tested ? @[ @"SKYROOM_TEST=", @"SKYROOM_AUTOMATION_SUPPORT=", @"XCTEST_VERBOSE=", @"DYLD_FRAMEWORK_PATH=", @"DYLD_LIBRARY_PATH=" ] : @[];
  NSArray *own = [d[@"env"] ?: @[] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *kv, id b) {
    for (NSString *name in forTests) {
      if ([kv hasPrefix:name]) {
        return YES;
      }
    }
    for (NSString *prefix in @[ @"DYLD_", @"SIMBOX_", @"SIMNS_", @"SIMULATOR_", @"SKYROOM_", @"XPC_", @"__XPC_" ]) {
      if ([kv hasPrefix:prefix]) {
        return NO;
      }
    }
    return YES;
  }]];
  NSMutableDictionary *vars = [NSMutableDictionary dictionaryWithDictionary:d[@"variables"] ?: @{}];
  vars[@"SKYROOM_SETTINGS"] = Variable(d, @"SKYROOM_SETTINGS");
  vars[@"DYLD_INSERT_LIBRARIES"] = [libraries componentsJoinedByString:@":"];
  vars[@"OS_ACTIVITY_TOOLS_PRIVACY"] = vars[@"OS_ACTIVITY_TOOLS_OVERSIZE"] = @"1";   // src/log/log.m
  r.env = [SREnvironment environment:own withOverrides:vars];
  return nil;
}

- (void)copyMacAppOf:(SRRequest *)r then:(dispatch_block_t)done {
  [self appsChanged];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *problem = nil;
    NSArray<NSString *> *lacks = nil;
    SRMacRun *run = SRMacCopy(r.copiedApp, &lacks, &problem);
    dispatch_async(dispatch_get_main_queue(), ^{
      [self->_runs giveUp:r because:problem];
      r.macRun = run;
      r.lacks = lacks;
      [self run:r inCopy:[run.folder stringByAppendingPathComponent:r.copiedApp.lastPathComponent]];
      done();
    });
  });
}

- (void)endMac:(SRRequest *)r {
  SRMacRun *run = r.macRun;
  r.macRun = nil;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    [run end];
  });
}

- (NSString *)spawnMac:(SRRequest *)r {
  for (NSString *lack in r.lacks) {
    dprintf(r.fd2, "skyroom: the app runs without %s\n", lack.UTF8String);
  }
  [self willUseContainerOf:r];
  NSString *home = [SREnvironment createContainerForIdentifier:r.identifier profile:r.profile];
  NSMutableArray *env = [[SREnvironment environment:r.env withOverrides:@{
    @"HOME": home, @"CFFIXED_USER_HOME": home, @"TMPDIR": [home stringByAppendingString:@"/tmp/"],
    @"SKYROOM_RUN": r.macRun.folder, @"SKYROOM_APP": r.copiedApp,
    @"SKYROOM_MISFITS": [SREnvironment.misfitsDirectory stringByAppendingPathComponent:[self systemOf:r]],
  }] mutableCopy];
  NSArray *argv = [SRIsolation isolateMacApp:r.argv home:home env:env];
  int fds[3] = { r.fd0, r.fd1, r.fd2 };
  NSString *problem = nil;
  r.session.keptOpen = r.macRun.lock;
  return [r.session spawnArgv:argv env:env cwd:@"/" bootstrap:MACH_PORT_NULL fds:fds from:nil error:&problem] ? nil : problem;
}
@end
