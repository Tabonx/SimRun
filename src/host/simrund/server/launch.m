// launch.m — launching an app (server.h).
#import "server.h"

@implementation SRServer (Launch)
// `base` (the launcher's environment, or a client's) with the simulator environment for `r`'s runtime and device, the
// libraries to inject (SIMNS_INSERT: SimRun's for the runtime's platform, then `extra`) and SimRun's framebuffer;
// then `overrides`.
- (NSArray<NSString *> *)environmentFrom:(NSArray<NSString *> *)base for:(SRRequest *)r extraLibrary:(NSString *)extra
                               overrides:(NSDictionary<NSString *, NSString *> *)overrides {
  SRPlatform platform = [SRRuntime runtimeAtRoot:r.runtimeRoot].platform ?: SRPlatformIOS;
  NSMutableDictionary *vars = [[SREnvironment simulatorVariablesForRoot:r.runtimeRoot deviceType:r.device] mutableCopy];
  vars[@"SIMNS_INSERT"] = [SREnvironment injectedLibrariesForPlatform:platform extra:extra];
  vars[@"SIMULATOR_FRAMEBUFFER_FRAMEWORK"] = [SREnvironment framebufferFrameworkForPlatform:platform];
  if (r.headless) {
    vars[@"SCRIPT_PRELOAD"] = @"1";   // it is there to be scripted: accessibility loads after its first frame (docs/scripting.md)
  }
  if (overrides) {
    [vars addEntriesFromDictionary:overrides];
  }
  return [SREnvironment environment:base withOverrides:vars];
}

// A device build runs as its simulator copy (devicebuild.h). Making one takes a moment, on another queue; `r`
// waits in _preparing meanwhile. Then, or right away for any other app, it is enqueued.
- (void)prepare:(SRRequest *)r {
  NSString *copy = r.deviceBuild ? [SRDeviceBuild currentCopyOfApp:r.deviceBuild] : nil;
  if (!r.deviceBuild || copy) {
    [self enqueue:r inCopy:copy];
    return;
  }
  [_idleTimer invalidate];
  _idleTimer = nil;
  [_preparing addObject:r];
  [_launcher reloadState];
  if (r.clientRequest && r.fd2 >= 0) {
    dprintf(r.fd2, "simrun: %s is built for devices; converting a copy for the Simulator\n", r.deviceBuild.lastPathComponent.UTF8String);
  }
  NSString *app = r.deviceBuild;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *err, *made = [SRDeviceBuild simulatorCopyOfApp:app error:&err];
    dispatch_async(dispatch_get_main_queue(), ^{
      [self->_preparing removeObject:r];
      if (!made) {
        r.problem = err;
        [self launch:r];
        return;
      }
      [self enqueue:r inCopy:made];
    });
  });
}
// `r` with a device build's executable and working directory moved into its simulator copy `copy`
- (void)enqueue:(SRRequest *)r inCopy:(NSString *)copy {
  if (copy) {
    NSString *exe = r.argv.firstObject;
    if ([exe hasPrefix:[r.deviceBuild stringByAppendingString:@"/"]]) {
      exe = [copy stringByAppendingString:[exe substringFromIndex:r.deviceBuild.length]];
    }
    r.argv = [@[ exe ] arrayByAddingObjectsFromArray:[r.argv subarrayWithRange:NSMakeRange(1, r.argv.count - 1)]];
    if ([r.cwd isEqualToString:r.deviceBuild]) {
      r.cwd = copy;
    }
  }
  [self enqueue:r];
}
- (void)enqueue:(SRRequest *)r {
  [_idleTimer invalidate];
  _idleTimer = nil;
  SRSimns *ns = [SRRuntime runtimeAtRoot:r.runtimeRoot] ? [self simnsForRoot:r.runtimeRoot] : nil;
  if (!ns) {
    [self launch:r];   // it reports the failure
  } else if (ns.control) {
    [self launchFromTemplate:r];
  } else {
    [_pending addObject:r];
    [_launcher reloadState];
  }
}

// Launches `r` as a fork of the app's template (template.h), which its first launch waits for. Not a sandboxed app: the
// sandbox is there before dyld, and a template has none.
- (void)launchFromTemplate:(SRRequest *)r {
  if (r.problem || !r.argv.firstObject.absolutePath || [r.env containsObject:@"SIMRUN_TEMPLATES=0"] || [self runtimeProblemFor:r runtime:[SRRuntime runtimeAtRoot:r.runtimeRoot]]) {
    [self launch:r];
    return;
  }
  NSArray *env = [self appEnvironmentFrom:r.env executable:r.argv.firstObject profile:r.profile];
  if ([SRIsolation wantedBy:env]) {
    [self launch:r];
    return;
  }
  [_preparing addObject:r];
  [_templates templateForArgv:r.argv env:env bootstrap:^mach_port_t {
    return [self newNamespaceIn:self->_simns[r.runtimeRoot.stringByStandardizingPath]];
  } then:^(SRTemplate *t) {
    [self->_preparing removeObject:r];
    r.launchTemplate = t;
    [self launch:r];
  }];
}

// The app's environment: the client's (or the launcher's), aimed at this server's simns and at the app's own data
// container (HOME), with the shared data directory for what is managed centrally (keychain, app groups, daemons).
// The display the app renders into (simfb, the window) is SIMULATOR_MAINSCREEN_* in pixels (the device type's screen);
// its scene (the scenes module) is that size unless SCENES_W/SCENES_H/SCENES_SCALE say otherwise. Then the display follows
// the scene, or a smaller scene would draw into a corner of a bigger display.
- (NSDictionary<NSString *, NSString *> *)displayVariablesForScene:(NSArray<NSString *> *)env {
  NSMutableDictionary *vars = [NSMutableDictionary dictionary];
  for (NSString *kv in env) {
    NSRange eq = [kv rangeOfString:@"="];
    if (eq.location != NSNotFound && ([kv hasPrefix:@"SCENES_"] || [kv hasPrefix:@"SIMULATOR_MAINSCREEN_"])) {
      vars[[kv substringToIndex:eq.location]] = [kv substringFromIndex:NSMaxRange(eq)];
    }
  }
  if (!vars[@"SCENES_W"] && !vars[@"SCENES_H"] && !vars[@"SCENES_SCALE"]) {
    return @{};
  }
  double dscale = [vars[@"SIMULATOR_MAINSCREEN_SCALE"] doubleValue] ?: 3;   // the display's, as the scenes module defaults to
  double dw = ([vars[@"SIMULATOR_MAINSCREEN_WIDTH"] doubleValue] ?: 1206) / dscale, dh = ([vars[@"SIMULATOR_MAINSCREEN_HEIGHT"] doubleValue] ?: 2622) / dscale;
  double w = vars[@"SCENES_W"] ? [vars[@"SCENES_W"] doubleValue] : dw, h = vars[@"SCENES_H"] ? [vars[@"SCENES_H"] doubleValue] : dh;
  double scale = vars[@"SCENES_SCALE"] ? [vars[@"SCENES_SCALE"] doubleValue] : dscale;
  if (w <= 0 || h <= 0 || scale <= 0) {
    return @{};
  }
  return @{ @"SIMULATOR_MAINSCREEN_WIDTH": [NSString stringWithFormat:@"%.0f", round(w * scale)],
            @"SIMULATOR_MAINSCREEN_HEIGHT": [NSString stringWithFormat:@"%.0f", round(h * scale)],
            @"SIMULATOR_MAINSCREEN_SCALE": [NSString stringWithFormat:@"%f", scale] };
}

- (NSArray<NSString *> *)appEnvironmentFrom:(NSArray<NSString *> *)env executable:(NSString *)exe profile:(NSString *)profile {
  NSString *data = [SREnvironment deviceDataDirectoryForPlatform:[SRAppInfo platformOfExecutable:exe]];
  NSString *home = [SREnvironment createContainerForIdentifier:[SREnvironment containerIdentifierForExecutable:exe] profile:profile];
  env = [SREnvironment environment:env withOverrides:@{
    @"HOME": home, @"CFFIXED_USER_HOME": home, @"TMPDIR": [home stringByAppendingString:@"/tmp/"],
    @"SIMULATOR_SHARED_RESOURCES_DIRECTORY": data, @"IPHONE_SHARED_RESOURCES_DIRECTORY": data,
  }];
  env = [SREnvironment environment:env withOverrides:[self displayVariablesForScene:env]];
  NSString *insert = nil;
  NSMutableArray *out = [NSMutableArray array];
  for (NSString *kv in env) {
    if ([kv hasPrefix:@"SIMNS_INSERT="]) {
      insert = [kv substringFromIndex:13];
    }
    if ([kv hasPrefix:@"DYLD_INSERT_LIBRARIES="] || [kv hasPrefix:@"XPC_SIMULATOR_LAUNCHD_NAME="] || [kv hasPrefix:@"XPC_FLAGS="] ||
        [kv hasPrefix:@"XPC_SERVICE_NAME="] || [kv hasPrefix:@"SIMNS_"] || [kv hasPrefix:@"SIMRUN_HOST_INTL="] ||
        [kv hasPrefix:@"SIMRUN_PROFILE="]) {
      continue;
    }
    [out addObject:kv];
  }
  if (profile) {
    [out addObject:[@"SIMRUN_PROFILE=" stringByAppendingString:profile]];
  }
  NSString *intl = [SREnvironment hostInternationalSettings];   // read at each launch: follows changes on the Mac
  if (intl) {
    [out addObject:[@"SIMRUN_HOST_INTL=" stringByAppendingString:intl]];
  }
  [out addObject:@"XPC_SIMULATOR_LAUNCHD_NAME=dev.simrun.simns"];   // value unused; makes sim libxpc use our bootstrap port
  [out addObject:@"XPC_FLAGS=0x0"];
  NSString *determinism = [SREnvironment determinismLibraryForPlatform:[SRAppInfo platformOfExecutable:exe] environment:out];
  if (insert.length && determinism) {   // first: the others start on the app's clock
    insert = [NSString stringWithFormat:@"%@:%@", determinism, insert];
  }
  if (insert.length) {
    [out addObject:[@"DYLD_INSERT_LIBRARIES=" stringByAppendingString:insert]];
  }
  return out;
}

// Why `r`'s executable can't run on `rt` (it is built for another platform's Simulator, or its minimum OS is newer:
// dyld would refuse to load it and the app would just exit), or nil.
- (NSString *)runtimeProblemFor:(SRRequest *)r runtime:(SRRuntime *)rt {
  NSString *exe = r.argv.firstObject;
  if (!exe.absolutePath && r.cwd) {
    exe = [r.cwd stringByAppendingPathComponent:exe];   // a client's path is relative to its cwd
  }
  NSString *name = r.title ?: r.argv.firstObject.lastPathComponent;
  SRPlatform platform = [SRAppInfo platformOfExecutable:exe];
  if (![platform isEqualToString:rt.platform]) {
    return [NSString stringWithFormat:@"%@ is built for the %@ Simulator, and can't run on %@.", name, platform, rt.name];
  }
  NSString *min = [SRAppInfo minimumOSVersionOfExecutable:exe];
  if (!min || [min compare:rt.version options:NSNumericSearch] != NSOrderedDescending) {
    return nil;
  }
  NSString *how = r.clientRequest
      ? @"Run it on a newer runtime with simrun run --runtime (simrun runtimes lists them)."
      : [platform isEqualToString:SRPlatformIOS]
      ? @"Choose a newer runtime for it in its Launch Options (in the launcher), or for SimRun in SimRun ▸ iOS Runtime."
      : @"Choose a newer runtime for it in its Launch Options (in the launcher).";
  return [NSString stringWithFormat:@"%@ requires %@ %@ or later, but it would run on %@. %@", name, platform, min, rt.name, how];
}

// The screen `env` gives the app (SIMULATOR_MAINSCREEN_*), in points, for the app's window.
static NSSize ScreenSize(NSDictionary<NSString *, NSString *> *env) {
  double w = env[@"SIMULATOR_MAINSCREEN_WIDTH"].doubleValue, h = env[@"SIMULATOR_MAINSCREEN_HEIGHT"].doubleValue;
  double scale = env[@"SIMULATOR_MAINSCREEN_SCALE"].doubleValue;
  return w > 0 && h > 0 && scale > 0 ? NSMakeSize(round(w / scale), round(h / scale)) : NSMakeSize(402, 874);
}

- (void)launch:(SRRequest *)r {
  if (r.eofSource && dispatch_source_testcancel(r.eofSource)) {   // its client went away while it waited (Ctrl-C)
    int fds[] = { r.fd0, r.fd1, r.fd2 };
    for (int i = 0; i < 3; i++) {
      if (fds[i] >= 0) {
        close(fds[i]);
      }
    }
    r.fd0 = r.fd1 = r.fd2 = -1;
    [self closeClient:r];
    [_launcher reloadState];
    [self scheduleIdleCheck];
    return;
  }
  NSMutableDictionary<NSString *, NSString *> *vars = [NSMutableDictionary dictionary];
  for (NSString *kv in [SREnvironment environment:r.env withOverrides:[self displayVariablesForScene:r.env]]) {
    NSRange eq = [kv rangeOfString:@"="];
    if (eq.location != NSNotFound && [kv hasPrefix:@"SIMULATOR_"]) {
      vars[[kv substringToIndex:eq.location]] = [kv substringFromIndex:NSMaxRange(eq)];
    }
  }
  NSString *title = r.title ?: @"SimRun";
  if (r.profile) {
    title = [NSString stringWithFormat:@"%@ — %@", title, r.profile];   // also names its log
  }
  SRSession *s = [[SRSession alloc] initWithTitle:title screenSize:ScreenSize(vars)
                                     cornerRadius:SRDeviceCornerRadius(vars[@"SIMULATOR_CAPABILITIES"])];
  s.appPath = r.appPath;
  s.headless = r.headless;
  r.session = s;
  [_active addObject:r];
  __weak SRServer *weakSelf = self;
  s.onExit = ^(SRSession *session, int status) {
    [weakSelf finish:r status:status];
  };
  if (![SRIsolation wantedBy:r.env]) {   // a template's forks are in no sandbox
    s.templateForHelper = ^(NSArray<NSString *> *argv, NSArray<NSString *> *env, void (^launch)(SRTemplate *)) {
      SRServer *me = weakSelf;
      [me->_helperTemplates templateForArgv:argv env:env bootstrap:^mach_port_t {
        return [me newNamespaceIn:me->_simns[r.runtimeRoot.stringByStandardizingPath]];
      } then:launch];
    };
  }
  s.onReady = ^(SRSession *session) {
    SRServer *me = weakSelf;
    [me->_launcher reloadState];
  };
  NSString *err = nil;
  mach_port_t ns = MACH_PORT_NULL;
  SRRuntime *rt = [SRRuntime runtimeAtRoot:r.runtimeRoot];
  if (r.problem) {
    err = r.problem;
  } else if (!rt) {
    err = [NSString stringWithFormat:@"Not an iOS or watchOS Simulator runtime: %@", r.runtimeRoot];
  } else if ((err = [self runtimeProblemFor:r runtime:rt])) {}
  else {
    ns = [self newNamespaceIn:_simns[r.runtimeRoot.stringByStandardizingPath]];
  }
  int fds[3] = { r.fd0, r.fd1, r.fd2 };
  NSString *exe = r.argv.firstObject;
  NSArray<NSString *> *argv = r.argv, *env = [self appEnvironmentFrom:r.env executable:exe profile:r.profile];
  if ([SRIsolation wantedBy:env]) {
    NSMutableArray *confined = [env mutableCopy];
    argv = [SRIsolation isolate:argv home:[SREnvironment containerPathForIdentifier:[SREnvironment containerIdentifierForExecutable:exe] profile:r.profile]
                         shared:[SREnvironment deviceDataDirectoryForPlatform:[SRAppInfo platformOfExecutable:exe]]
                          files:r.pickPresets env:confined];
    env = confined;
  }
  BOOL ok = ns && [s spawnArgv:argv env:env cwd:r.appPath ? @"/" : r.cwd bootstrap:ns fds:fds from:r.launchTemplate error:&err];
  r.launchTemplate = nil;
  if (ns) {
    mach_port_deallocate(mach_task_self(), ns);   // the app holds its own send right; simns frees the namespace after it
  }
  for (int i = 0; i < 3; i++) {
    if (fds[i] >= 0) {
      close(fds[i]);
    }
  }
  r.fd0 = r.fd1 = r.fd2 = -1;
  if (ok && r.captureFD >= 0) {
    [s captureOutputFrom:r.captureFD];
    r.captureFD = -1;
  }
  if (ok && r.headless) {
    [_pasteboard isolatePid:s.pid];
  }
  if (!ok) {
    LOG(@"launch failed: %@", err ?: @"no namespace");
    if (r.captureFD >= 0) {
      close(r.captureFD);
      r.captureFD = -1;
    }
    BOOL client = r.sock >= 0;
    [self reply:r dict:SRError(@"launch_failed", @"%@", err ?: @"simns did not create a namespace")];
    [s terminate];
    [_active removeObject:r];
    [self closeClient:r];
    if (r.onLaunch) {
      [self launched:r error:err ?: @"simns did not create a namespace"];
    } else if (!client && !r.headless) {
      NSAlert *al = [NSAlert new];
      al.messageText = [NSString stringWithFormat:@"Couldn't launch %@", r.title];
      al.informativeText = err ?: @"The SimRun helper (simns) did not respond.";
      [al runModal];
    }
    [_launcher reloadState];
    [self scheduleIdleCheck];
    return;
  }
  SRNoteWatchApps(r.appPath);   // for WatchConnectivity: the watch apps SimRun knows
  if (r.withWatchApp) {
    [self launchWatchAppsOf:r];
  }
  LOG(@"launched %@ pid %d%@%@", r.argv.firstObject.lastPathComponent, s.pid, r.profile ? [@" in profile " stringByAppendingString:r.profile] : @"",
      r.headless ? @", headless" : @"");
  [self reply:r dict:@{ @"pid": @(s.pid) }];
  [self launched:r error:nil];
  [_launcher reloadState];
}

- (void)launched:(SRRequest *)r error:(NSString *)err {
  void (^tell)(NSString *) = r.onLaunch;
  r.onLaunch = nil;
  if (tell) {
    tell(err);
  }
}

// An iPhone app's Watch apps (its Watch/ folder, as Xcode embeds them), run on the paired Apple Watch as installing the
// app puts them there: each one that isn't running yet, with no window if the app has none, its output in its log.
- (void)launchWatchAppsOf:(SRRequest *)r {
  if (!r.appPath || ![[SRRuntime runtimeAtRoot:r.runtimeRoot].platform isEqualToString:SRPlatformIOS]) {
    return;
  }
  NSString *dir = [r.appPath stringByAppendingPathComponent:@"Watch"];
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
    NSString *path = [dir stringByAppendingPathComponent:name];
    if (![name.pathExtension isEqualToString:@"app"] || [SRAppInfo problemWithAppAtPath:path]) {
      continue;
    }
    SRAppInfo *app = [SRAppInfo infoWithPath:path];
    if (![app.platform isEqualToString:SRPlatformWatchOS] || [self requestForApp:app profile:nil]) {
      continue;
    }
    SRRuntime *rt = [SREnvironment defaultRuntimeForPlatform:SRPlatformWatchOS];
    if (!rt) {
      LOG(@"%@ has a Watch app, but no watchOS runtime is installed", r.title);
      return;
    }
    SRRequest *w = [SRRequest new];
    w.argv = @[ app.executablePath ];
    w.title = app.name;
    w.appPath = app.path;
    w.bundleID = app.bundleIdentifier;
    w.runtimeRoot = rt.root;
    w.device = [SREnvironment defaultDeviceTypeForRuntime:rt];
    w.headless = r.headless;
    w.env = [self environmentFrom:[SREnvironment processEnvironment] for:w extraLibrary:nil overrides:nil];
    int p[2];
    pipe(p);
    w.fd0 = open("/dev/null", O_RDONLY);
    w.fd1 = p[1];
    w.fd2 = dup(p[1]);
    w.captureFD = p[0];
    LOG(@"running %@'s Watch app %@", r.title, app.name);
    [self prepare:w];
  }
}

- (void)finish:(SRRequest *)r status:(int)status {
  LOG(@"%@ (pid %d) exited, status %d", r.title, r.pid, status);
  if (r.headless) {
    [_pasteboard endIsolationOfPid:r.pid];
  }
  r.wasQuit = r.session.terminated;
  if (r.session.expired) {
    r.endedBecause = @"its background time was up and it still held a background task";
  }
  if (!r.endedBecause && [SRCrash isCrash:status asked:r.wasQuit]) {
    r.crash = [SRCrash new];
    r.crash.title = r.session.title;
    r.crash.bundleID = r.bundleID;
    r.crash.executable = r.argv.firstObject;
    r.crash.output = r.session.output;
    r.crash.logPath = r.logPath;
    r.crash.pid = r.pid;
    r.crash.status = status;
    [r.crash explain];
  }
  [_active removeObject:r];
  [_ended addObject:r];
  if (_ended.count > 100) {
    [_ended removeObjectAtIndex:0];
  }
  void (^answer)(void) = ^{
    if (r.crash) {
      LOG(@"%@", r.crash.text);
      [self reply:r dict:@{ @"crash": r.crash.text }];
    }
    [self reply:r dict:@{ @"exit": @(status) }];
    [self closeClient:r];
  };
  if (r.crash) {
    [r.crash whenExplained:answer];
  } else {
    answer();
  }
  [r didExit:status];
  [_launcher reloadState];
  [self scheduleIdleCheck];
}
@end
