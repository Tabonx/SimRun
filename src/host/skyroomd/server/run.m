// run.m — reading a `run` request (requests.m).
#import "server.h"

@implementation SRServer (Run)
- (void)runRequest:(NSDictionary *)d client:(SRClient *)client {
  if ([d[@"detach"] isEqual:@YES]) {
    [self runDetached:d client:client replacing:[self runWithID:SRString(d, @"replaces")]];
    return;
  }
  SRRequest *r = [SRRequest new];
  if (![client giveStdioTo:r]) {
    [client finish:SRError(@"usage", @"run without detach needs the client's stdin, stdout and stderr")];
    return;
  }
  r.client = client;
  NSString *err = [self prepareClientRun:r request:d];
  if (err) {
    LOG(@"launch failed: %@", err);
    [client finish:SRError(@"launch_failed", @"%@", err)];
    [r closeOutput];
    return;
  }
  __weak SRRequest *request = r;
  client.onGone = ^{   // Ctrl-C
    [self->_runs giveUp:request because:@"Its skyroom went away"];
  };
  SRClaim *other = [self prepare:r];
  if (other) {
    [self refuse:r because:[self whyNot:r besides:other]];
  }
}

// Something was built: its templates are loaded anew before the next launch asks for them.
- (void)builtRequest:(NSDictionary *)d client:(SRClient *)client {
  [_templates renewIn:d[@"products"]];
  [client finish:@{ @"ok": @YES }];
}

// Fills in `r` from a client's `run` request: the app, its profile, runtime and device, and its environment (the
// client's, with the simulator environment for those). Returns why it can't run, or nil.
- (NSString *)prepareClientRun:(SRRequest *)r request:(NSDictionary *)d {
  NSArray<NSString *> *argv = d[@"argv"];
  if (!argv.count) {
    return @"Nothing to run";
  }
  NSMutableDictionary *again = [d mutableCopy];
  again[@"replaces"] = again[@"data"] = nil;
  r.request = again;
  r.cwd = SRString(d, @"cwd") ?: @"/";
  NSString *target = argv.firstObject;
  if (!target.absolutePath) {
    target = [r.cwd stringByAppendingPathComponent:target];
  }
  target = target.stringByStandardizingPath;
  BOOL dir = NO;
  if (![NSFileManager.defaultManager fileExistsAtPath:target isDirectory:&dir]) {
    return [NSString stringWithFormat:@"No such file: %@", target];
  }
  NSString *exe = target;
  if (dir) {
    if (![target.pathExtension isEqualToString:@"app"]) {
      return [NSString stringWithFormat:@"Not an app or an executable: %@", target];
    }
    NSString *problem = [SRAppInfo problemWithAppAtPath:target];
    if (problem) {
      return problem;
    }
    r.appPath = target;
    SRAppInfo *info = [SRAppInfo infoWithPath:target];
    exe = info.executablePath;
    if (info.runsAsCopy) {
      r.copiedApp = target;
    }
  } else if ([target.stringByDeletingLastPathComponent.pathExtension isEqualToString:@"app"]) {
    r.appPath = target.stringByDeletingLastPathComponent;
  }
  if (r.appPath) {
    SRAppInfo *info = [SRAppInfo infoWithPath:r.appPath];
    r.title = info.name;
    r.bundleID = info.bundleIdentifier.length ? info.bundleIdentifier : nil;
  }
  else {
    r.title = exe.lastPathComponent;
  }
  r.argv = [@[ exe ] arrayByAddingObjectsFromArray:[argv subarrayWithRange:NSMakeRange(1, argv.count - 1)]];

  NSString *err = [SREnvironment problemWithProfileName:SRString(d, @"profile")];
  if (err) {
    return err;
  }
  r.profile = [SREnvironment profile:SRString(d, @"profile") of:r.identifier];
  r.headless = [d[@"headless"] isEqual:@YES];
  r.opening = r.headless ? SROpeningNone : SRIsPerson(d[@"caller"] ?: r.owner) ? SROpeningFront : SROpeningBehind;
  return [self prepareSimulatorRun:r request:d] ?: [self readDataOf:r from:d[@"data"]];
}
// The part of iOS: files, runtime and device.
- (NSString *)prepareSimulatorRun:(SRRequest *)r request:(NSDictionary *)d {
  for (NSString *p in d[@"writable"]) {
    if (!p.absolutePath) {
      return [NSString stringWithFormat:@"%@ isn't an absolute path", p];
    }
  }
  r.writable = d[@"writable"];
  if (d[@"pick"]) {
    NSMutableArray *presets = [NSMutableArray array];
    for (NSString *p in d[@"pick"]) {
      NSString *path = (p.absolutePath ? p : [r.cwd stringByAppendingPathComponent:p]).stringByStandardizingPath;
      if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
        return [NSString stringWithFormat:@"No such file (--pick): %@", path];
      }
      [presets addObject:path];
    }
    r.pickPresets = presets;
  }
  NSString *rtSpec = SRString(d, @"runtime"), *devSpec = SRString(d, @"device");
  SRRuntime *rt = rtSpec ? [SREnvironment runtimeMatching:rtSpec] : [SREnvironment defaultRuntime];
  if (!rt && rtSpec) {
    return [NSString stringWithFormat:@"No installed iOS runtime matches \"%@\": skyroom runtimes lists them, xcrun simctl runtime scan-and-mount mounts a missing one", rtSpec];
  }
  if (!rt) {
    return @"No iOS Simulator runtime is installed. If one is, mount it: xcrun simctl runtime scan-and-mount";
  }
  r.device = devSpec ? [SREnvironment deviceTypeWithIdentifier:devSpec runtime:rt] : [SREnvironment defaultDeviceTypeForRuntime:rt];
  if (devSpec && !r.device && !rtSpec) {
    for (SRRuntime *other in [SREnvironment installedRuntimes]) {
      if ((r.device = [SREnvironment deviceTypeWithIdentifier:devSpec runtime:other])) {
        rt = other;
        break;
      }
    }
  }
  r.runtimeRoot = rt.root;
  if (devSpec && !r.device) {
    return [NSString stringWithFormat:@"%@ has no device type \"%@\" (skyroom devices --runtime %@ lists them)", rt.name, devSpec, rt.build];
  }
  NSMutableDictionary *vars = [NSMutableDictionary dictionaryWithDictionary:d[@"variables"] ?: @{}];
  [vars addEntriesFromDictionary:SRLaunchVariables(d) ?: @{}];
  r.env = [self environmentFrom:d[@"env"] ?: @[] for:r extraLibrary:SRString(d, @"insert") overrides:vars];
  return nil;
}
- (NSString *)readDataOf:(SRRequest *)r from:(NSDictionary *)data {
  if (!data) {
    return nil;
  }
  NSString *name = SRString(data, @"state");
  r.data = name ? SRStateNamed(name, r.identifier) : @{ @"id": r.identifier };
  r.ends = data[@"ends"];
  return r.data ? nil : [NSString stringWithFormat:@"%@ has no state \"%@\" any more", r.title, name];
}
@end
