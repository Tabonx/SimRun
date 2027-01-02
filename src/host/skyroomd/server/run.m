// run.m — reading a `run` request (requests.m).
#import "server.h"
#import "closed/closed.h"

NSString *SRRuntimeSpec(NSDictionary *request) {
  return SRString(request, @"runtime") ?: SRString(request, @"defaultRuntime");
}
SRRuntime *SRRuntimeFor(NSDictionary *request) {
  NSString *spec = SRRuntimeSpec(request);
  return spec ? [SREnvironment runtimeMatching:spec] : request[@"defaultRuntime"] ? [SREnvironment usualRuntime] : [SREnvironment defaultRuntime];
}
NSString *SRNoRuntime(NSString *spec) {
  return spec ? [NSString stringWithFormat:@"No installed iOS runtime matches \"%@\": skyroom runtimes lists them, xcrun simctl runtime scan-and-mount mounts a missing one", spec]
              : @"No iOS Simulator runtime is installed. If one is, mount it: xcrun simctl runtime scan-and-mount";
}

BOOL SRIsAskedByOwn(NSDictionary *run) {
  return [run[@"caller"] ?: run[@"owner"] isEqual:SR_OWN];
}
// The files that a `run` request has SkyRoom or an iOS app open. A macOS app can't reach what its arguments name there.
static NSArray<NSString *> *FilesOf(NSDictionary *d) {
  NSMutableArray *files = [NSMutableArray arrayWithArray:d[@"pick"] ?: @[]];
  [files addObjectsFromArray:d[@"writable"] ?: @[]];
  NSURL *url = [NSURL URLWithString:d[@"launch"][@"args"][@"url"] ?: @""];
  [files addObjectsFromArray:url.fileURL && url.path ? @[ url.path ] : @[]];
  [files addObjectsFromArray:[SRString(d, @"insert") componentsSeparatedByString:@":"] ?: @[]];
  for (NSString *name in @[ @"AUDIO_INPUT", @"CAMERA_INPUT", @"NETWORK_RECORD", @"NETWORK_REPLAY" ]) {
    NSString *file = d[@"variables"][name] ?: SRValuesOf(d[@"env"], name).lastObject;
    [files addObjectsFromArray:file ? @[ file ] : @[]];
  }
  NSString *runtime = SRRuntimeSpec(d);
  [files addObjectsFromArray:runtime ? @[ runtime ] : @[]];
  NSString *plan = SRValuesOf(d[@"env"], @"SKYROOM_TEST").lastObject;
  NSData *json = plan ? [NSData dataWithContentsOfFile:plan] : nil;
  NSString *tests = json ? SRString([NSJSONSerialization JSONObjectWithData:json options:0 error:nil], @"bundle") : nil;
  [files addObjectsFromArray:tests ? @[ tests ] : @[]];
  return files;
}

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
    [client finish:SRError(r.refusedWith ?: @"launch_failed", @"%@", err)];
    [r closeOutput];
    return;
  }
  __weak SRRequest *request = r;
  client.onGone = ^{   // Ctrl-C
    [self->_runs giveUp:request because:@"Its skyroom went away"];
  };
  r.onMove = ^(SRRequest *moved) {
    NSString *misfits = moved.state == SRRunUsable || moved.state == SRRunEnded ? [self misfitsOf:moved] : nil;
    if (misfits) {
      [moved.client send:@{ @"pid": @(moved.pid), @"lacks": misfits }];
    }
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
  NSString *closed = SRIsAskedByOwn(d) ? nil : SRProblemWithPaths([@[ target ] arrayByAddingObjectsFromArray:FilesOf(d)]);
  if (closed) {
    return closed;
  }
  BOOL dir = NO;
  if (![NSFileManager.defaultManager fileExistsAtPath:target isDirectory:&dir]) {
    return [NSString stringWithFormat:@"No such file: %@", target];
  }
  NSString *exe = target;
  NSString *named = nil;
  if (!dir && [target.stringByDeletingLastPathComponent hasSuffix:@".app/Contents/MacOS"]) {   // as one names the executable to run it
    named = target;
    target = target.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    dir = YES;
  }
  if (dir) {
    if (![target.pathExtension isEqualToString:@"app"]) {
      return [NSString stringWithFormat:@"Not an app or an executable: %@", target];
    }
    SRAppInfo *info = [SRAppInfo infoWithPath:target];
    NSString *problem = info.mac ? [SRAppInfo problemWithMacAppAtPath:target] : [SRAppInfo problemWithAppAtPath:target];
    if (problem) {
      return problem;
    }
    r.appPath = target;
    r.mac = info.mac;
    exe = info.executablePath;
    if (named && ![named isEqualToString:exe]) {
      return [NSString stringWithFormat:@"%@ is a program inside a macOS app. Run the app %@, which starts %@", named, target, exe.lastPathComponent];
    }
    if (info.runsAsCopy) {
      r.copiedApp = target;
    }
  } else if ([target.stringByDeletingLastPathComponent.pathExtension isEqualToString:@"app"]) {
    r.appPath = target.stringByDeletingLastPathComponent;
  } else if ([SRAppInfo isMacExecutable:target]) {
    r.mac = YES;
    r.copiedApp = target;
  }
  if (r.mac && !r.appPath && !SRHasTests(d)) {
    return [NSString stringWithFormat:@"%@ is a macOS program and no app. Run it without SkyRoom, or give the .app it belongs to", target];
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
  if (r.mac) {
    return [self prepareMacRun:r request:d];
  }
  return [self prepareSimulatorRun:r request:d] ?: [self readDataOf:r from:d[@"data"]];
}
// The part of iOS: files, runtime and device.
- (NSString *)prepareSimulatorRun:(SRRequest *)r request:(NSDictionary *)d {
  NSString *closed = SRIsAskedByOwn(d) ? nil : SRProblemWithPaths([r.argv subarrayWithRange:NSMakeRange(1, r.argv.count - 1)]);
  if (closed) {
    return closed;
  }
  for (NSString *p in d[@"writable"]) {
    if (!p.absolutePath) {
      return [NSString stringWithFormat:@"%@ isn't an absolute path", p];
    }
  }
  r.writable = d[@"writable"];
  NSString *rtSpec = SRRuntimeSpec(d), *devSpec = SRString(d, @"device");
  SRRuntime *rt = SRRuntimeFor(d);
  if (!rt) {
    return SRNoRuntime(rtSpec);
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
