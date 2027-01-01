// launch.m — launching an app (server.h).
#import "server.h"
#include <notify.h>

@implementation SRServer (Launch)
// `base` (a client's environment) with the simulator environment for `r`'s runtime and device, the
// libraries to inject (SIMNS_INSERT: SkyRoom's, then `extra`) and SkyRoom's framebuffer;
// then `overrides`.
- (NSArray<NSString *> *)environmentFrom:(NSArray<NSString *> *)base for:(SRRequest *)r extraLibrary:(NSString *)extra
                               overrides:(NSDictionary<NSString *, NSString *> *)overrides {
  NSMutableDictionary *vars = [[SREnvironment simulatorVariablesForRoot:r.runtimeRoot deviceType:r.device] mutableCopy];
  vars[@"SIMNS_INSERT"] = [SREnvironment injectedLibrariesWithExtra:extra];
  vars[@"SIMULATOR_FRAMEBUFFER_FRAMEWORK"] = [SREnvironment framebufferFramework];
  if (r.headless) {
    vars[@"SCRIPT_PRELOAD"] = @"1";   // it is there to be scripted: accessibility loads after its first frame (docs/scripting.md)
    base = [base arrayByAddingObject:@"TEXTINPUT_BLINK=0"];   // the first one counts, which may be the client's
  }
  if (overrides) {
    [vars addEntriesFromDictionary:overrides];
  }
  return [SREnvironment environment:base withOverrides:vars];
}

- (void)appsChanged {
  [self nameWindows];
  [self updateDockIcon];
  [self refreshInspectors];
  notify_post(SKYROOMD_CHANGED);
}

- (void)start:(NSDictionary *)request replacing:(SRRequest *)before opening:(SROpening)opening then:(void (^)(SRRequest *, NSString *))done {
  NSMutableDictionary *d = [request mutableCopy];
  d[@"launch"] = nil;   // what it was launched for once
  SRRequest *r = [SRRequest new];
  r.replaces = before;
  void (^failed)(NSString *) = ^(NSString *why) {
    if (done) {
      done(nil, why);
    } else if (!r.showsProblem) {
      NSAlert *al = [NSAlert new];
      al.messageText = [NSString stringWithFormat:@"Couldn't launch %@", r.title ?: before.title];
      al.informativeText = why;
      [al performSelector:@selector(runModal) withObject:nil afterDelay:0];   // in a block of the main queue it would hold up all others, and every client
    }
  };
  NSString *err = [self prepareClientRun:r request:d];
  r.opening = opening;
  if (err) {
    [self couldNotStart:r because:err];
    failed(err);
    return;
  }
  SRClaim *other = [self prepare:r];
  if (!other) {
    r.onMove = ^(SRRequest *moved) {
      if (moved.state == SRRunRefused) {
        failed(moved.problem);
      } else if (moved.state == SRRunRunning && done) {
        done(moved, nil);
      }
    };
    return;
  }
  NSString *why = [[self whyNot:r besides:other] stringByAppendingString:@"."];
  if (done) {
    done(nil, why);
  } else if (before && other.run.replaces == before) {
    return;
  } else if (other.data) {
    [self couldNotStart:r because:why];
    failed(why);
  } else {
    other.run.opening = SROpeningFront;
    [other.run.session openWindow:SROpeningFront];
    [before.endedSession closeWindow];
  }
}

- (NSString *)whyNot:(SRClaim *)c besides:(SRClaim *)other {
  return [NSString stringWithFormat:other.data           ? @"The data of %@ in profile %@ is being replaced"
                                    : !other.run.running ? @"%@ is already being launched in profile %@"
                                    : c.data             ? @"Another run of %@ has started in profile %@"
                                                         : @"%@ is already running in profile %@", c.title, c.profile ?: @"default"];
}
- (void)makeWayFor:(SRClaim *)c then:(dispatch_block_t)done {
  dispatch_group_t gone = dispatch_group_create();
  NSArray<SRRequest *> *ending = [_runs endingFor:c];
  for (SRRequest *other in ending) {
    dispatch_group_enter(gone);
    [other afterExit:^{
      dispatch_group_leave(gone);
    }];
    other.session.keepsWindow |= other == c.run.replaces;
    if (!other.session.terminated) {
      [other.session terminate];
    }
  }
  dispatch_group_notify(gone, dispatch_get_main_queue(), ^{
    c.run.started = ending.count ? NSDate.date : c.run.started;
    done();
  });
}

- (void)couldNotStart:(SRRequest *)r because:(NSString *)err {
  LOG(@"launch failed: %@", err);
  r.showsProblem = r.replaces.endedSession != nil;
  if (r.showsProblem) {
    [self show:err startingAgain:r.replaces];
  }
  r.replaces = nil;
}
- (void)refuse:(SRRequest *)r because:(NSString *)why {
  r.problem = why;
  [r closeOutput];
  [self endMac:r];
  r.replaces = r.replaces ?: [self windowLeftFor:r];
  [self couldNotStart:r because:why];
  [r.client finish:SRError(@"launch_failed", @"%@", why)];
  r.client = nil;
  [_runs move:r to:SRRunRefused];
  [self appsChanged];
  [self scheduleIdleCheck];
}

// The window that a run which has failed left open, for another run of the same app: the crash is dealt with.
- (SRRequest *)windowLeftFor:(SRRequest *)r {
  for (SRRequest *old in r.opening == SROpeningNone ? @[] : _runs.ended.reverseObjectEnumerator.allObjects) {
    if (old.endedSession && old.byPerson == r.byPerson && [old.identifier isEqual:r.identifier] && [SREnvironment profile:old.profile isProfile:r.profile]) {
      return old;
    }
  }
  return nil;
}

- (SRClaim *)prepare:(SRRequest *)r {
  SRClaim *other = [_runs hold:r];
  if (other) {
    return other;
  }
  [self quit:r after:(pid_t)[r.request[@"while"] intValue]];
  [self copyAppOf:r then:^{
    [self->_runs giveUp:r because:[self runtimeProblemFor:r]];
    [self makeWayFor:r then:^{
      if (r.state == SRRunWaiting) {
        [self->_runs giveUp:r because:(r.client ? nil : [self openLogOf:r]) ?: [self giveDataTo:r]];
      }
      if (r.state == SRRunWaiting) {
        [self start:r];
      } else {
        [self refuse:r because:r.problem];
      }
    }];
  }];
  return nil;
}
// A device build and an unsealed app run as a copy (devicebuild.h). Making one takes a moment, on another queue.
- (void)copyAppOf:(SRRequest *)r then:(dispatch_block_t)done {
  if (r.mac) {
    [self copyMacAppOf:r then:done];
    return;
  }
  NSString *app = r.copiedApp, *current = app ? [SRDeviceBuild currentCopyOfApp:app] : nil;
  if (!app || current) {
    [self run:r inCopy:current];
    done();
    return;
  }
  [self appsChanged];
  if (r.fd2 >= 0) {
    dprintf(r.fd2, "skyroom: %s can't run as it is built; converting and signing a copy\n", app.lastPathComponent.UTF8String);
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *err, *made = [SRDeviceBuild simulatorCopyOfApp:app error:&err];
    dispatch_async(dispatch_get_main_queue(), ^{
      [self->_runs giveUp:r because:made ? nil : err];
      [self run:r inCopy:made];
      done();
    });
  });
}
// `r` with the executable and working directory of an app that runs as a copy moved into `copy`
- (void)run:(SRRequest *)r inCopy:(NSString *)copy {
  if (copy) {
    NSString *exe = r.argv.firstObject;
    if ([exe isEqualToString:r.copiedApp] || [exe hasPrefix:[r.copiedApp stringByAppendingString:@"/"]]) {
      exe = [copy stringByAppendingString:[exe substringFromIndex:r.copiedApp.length]];
    }
    r.argv = [@[ exe ] arrayByAddingObjectsFromArray:[r.argv subarrayWithRange:NSMakeRange(1, r.argv.count - 1)]];
    if ([r.cwd isEqualToString:r.copiedApp]) {
      r.cwd = copy;
    }
  }
}
- (void)start:(SRRequest *)r {
  [_runs move:r to:SRRunStarting];
  SRSimns *ns = [SRRuntime runtimeAtRoot:r.runtimeRoot] ? [self simnsForRoot:r.runtimeRoot] : nil;
  [self when:ns up:^{
    if (ns && !ns.control) {
      [self->_runs giveUp:r because:@"SkyRoom's helper simns died while starting"];
    }
    [self launchFromTemplate:r];
  }];
}

// Launches `r` as a fork of the app's template (template.h), which its first launch waits for. Not a sandboxed app: the
// sandbox is there before dyld, and a template has none.
- (void)launchFromTemplate:(SRRequest *)r {
  if (r.state == SRRunGivenUp || !_simns[r.runtimeRoot] || !r.argv.firstObject.absolutePath || [r.env containsObject:@"SKYROOM_TEMPLATES=0"]) {
    [self launch:r from:nil];
    return;
  }
  [self willUseContainerOf:r];
  NSArray *env = [self appEnvironmentFrom:r.env executable:r.argv.firstObject profile:r.profile];
  if ([SRIsolation wantedBy:env]) {
    [self launch:r from:nil];
    return;
  }
  NSString *root = r.runtimeRoot;
  [_templates templateForArgv:r.argv env:env bootstrap:^mach_port_t {
    return [self newNamespaceIn:self->_simns[root] container:nil];
  } then:^(SRTemplate *t) {
    [self launch:r from:t];
  }];
}

// The app's environment: the client's, aimed at this server's simns and at the app's own data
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
  NSString *data = [SREnvironment dataDirectory], *ident = [SREnvironment containerIdentifierForExecutable:exe];
  NSString *home = [SREnvironment createContainerForIdentifier:ident profile:profile];
  env = [SREnvironment environment:env withOverrides:@{
    @"HOME": home, @"CFFIXED_USER_HOME": home, @"TMPDIR": [home stringByAppendingString:@"/tmp/"],
    @"SIMULATOR_SHARED_RESOURCES_DIRECTORY": data, @"IPHONE_SHARED_RESOURCES_DIRECTORY": data,
    @"SKYROOM_SHARED": [SREnvironment sharedDirectoryForIdentifier:ident profile:profile],
    @"OS_ACTIVITY_TOOLS_PRIVACY": @"1", @"OS_ACTIVITY_TOOLS_OVERSIZE": @"1",   // src/log/log.m
  }];
  env = [SREnvironment environment:env withOverrides:[self displayVariablesForScene:env]];
  NSString *insert = nil;
  NSMutableArray *out = [NSMutableArray array];
  for (NSString *kv in env) {
    if ([kv hasPrefix:@"SIMNS_INSERT="]) {
      insert = [kv substringFromIndex:13];
    }
    if ([kv hasPrefix:@"DYLD_INSERT_LIBRARIES="] || [kv hasPrefix:@"XPC_SIMULATOR_LAUNCHD_NAME="] || [kv hasPrefix:@"XPC_FLAGS="] ||
        [kv hasPrefix:@"XPC_SERVICE_NAME="] || [kv hasPrefix:@"SIMNS_"] || [kv hasPrefix:@"SKYROOM_HOST_INTL="] ||
        [kv hasPrefix:@"SKYROOM_PROFILE="]) {
      continue;
    }
    [out addObject:kv];
  }
  if (profile) {
    [out addObject:[@"SKYROOM_PROFILE=" stringByAppendingString:profile]];
  }
  NSString *intl = [SREnvironment hostInternationalSettings];   // read at each launch: follows changes on the Mac
  if (intl) {
    [out addObject:[@"SKYROOM_HOST_INTL=" stringByAppendingString:intl]];
  }
  [out addObject:@"XPC_SIMULATOR_LAUNCHD_NAME=com.tabonx.skyroom.simns"];   // value unused; makes sim libxpc use our bootstrap port
  [out addObject:@"XPC_FLAGS=0x0"];
  NSString *determinism = [SREnvironment determinismLibraryForEnvironment:out];
  if (insert.length && determinism) {   // first: the others start on the app's clock
    insert = [NSString stringWithFormat:@"%@:%@", determinism, insert];
  }
  if (insert.length) {
    [out addObject:[@"DYLD_INSERT_LIBRARIES=" stringByAppendingString:insert]];
  }
  return out;
}

// Why `r`'s executable can't run on its runtime (its minimum OS is newer:
// dyld would refuse to load it and the app would just exit), or nil.
- (NSString *)runtimeProblemFor:(SRRequest *)r {
  if (r.mac) {
    return nil;
  }
  SRRuntime *rt = [SRRuntime runtimeAtRoot:r.runtimeRoot];
  if (!rt) {
    return [NSString stringWithFormat:@"Not an iOS Simulator runtime: %@", r.runtimeRoot];
  }
  NSString *exe = r.argv.firstObject;
  if (!exe.absolutePath && r.cwd) {
    exe = [r.cwd stringByAppendingPathComponent:exe];   // a client's path is relative to its cwd
  }
  NSString *name = r.title ?: r.argv.firstObject.lastPathComponent;
  NSString *min = [SRAppInfo minimumOSVersionOfExecutable:exe];
  if (!min || [min compare:rt.version options:NSNumericSearch] != NSOrderedDescending) {
    return nil;
  }
  NSString *how = ![r.owner isEqual:SR_OWN]
      ? @"Run it on a newer runtime with skyroom run --runtime (skyroom runtimes lists them)."
      : @"Choose a newer system with Run With…, or for SkyRoom in its Settings.";
  return [NSString stringWithFormat:@"%@ requires iOS %@ or later, but it would run on %@. %@", name, min, rt.name, how];
}

// The screen `env` gives the app (SIMULATOR_MAINSCREEN_*), in points, for the app's window.
static NSSize ScreenSize(NSDictionary<NSString *, NSString *> *env) {
  double w = env[@"SIMULATOR_MAINSCREEN_WIDTH"].doubleValue, h = env[@"SIMULATOR_MAINSCREEN_HEIGHT"].doubleValue;
  double scale = env[@"SIMULATOR_MAINSCREEN_SCALE"].doubleValue;
  return w > 0 && h > 0 && scale > 0 ? NSMakeSize(round(w / scale), round(h / scale)) : NSMakeSize(402, 874);
}

- (void)launch:(SRRequest *)r from:(SRTemplate *)launchTemplate {
  if (r.state == SRRunGivenUp) {
    [self refuse:r because:r.problem];
    return;
  }
  SRSession *s = [self sessionFor:r];
  NSString *problem = r.mac ? [self spawnMac:r] : [self spawn:r from:launchTemplate];
  [r closeOutput];
  if (problem) {
    s.onExit = nil;
    s.templateForHelper = nil;
    [_runs giveUp:r because:problem];
    [self refuse:r because:r.problem];
    return;
  }
  LOG(@"launched %@ pid %d%@%@", r.argv.firstObject.lastPathComponent, s.pid, r.profile ? [@" in profile " stringByAppendingString:r.profile] : @"",
      r.headless ? @", headless" : @"");
  [self record:r];
  [r.client send:@{ @"pid": @(s.pid) }];
  [_runs move:r to:SRRunRunning];
  SRLaunches *runs = _runs;
  __weak SRRequest *weakRequest = r;
  [s whenUsable:^{
    [runs move:weakRequest to:SRRunUsable];
  }];
  [self appsChanged];
}

- (SRSession *)sessionFor:(SRRequest *)r {
  NSMutableDictionary<NSString *, NSString *> *vars = [NSMutableDictionary dictionary];
  for (NSString *kv in [SREnvironment environment:r.env withOverrides:[self displayVariablesForScene:r.env]]) {
    NSRange eq = [kv rangeOfString:@"="];
    if (eq.location != NSNotFound && [kv hasPrefix:@"SIMULATOR_"]) {
      vars[[kv substringToIndex:eq.location]] = [kv substringFromIndex:NSMaxRange(eq)];
    }
  }
  NSString *title = r.title ?: @"SkyRoom";
  if (r.profile) {
    title = [NSString stringWithFormat:@"%@ — %@", title, r.profile];   // also names its log
  }
  SRSession *s = [[SRSession alloc] initWithTitle:title screenSize:ScreenSize(vars)
                                     cornerRadius:SRDeviceCornerRadius(vars[@"SIMULATOR_CAPABILITIES"])];
  s.appPath = r.appPath;
  s.drawsItself = r.mac;
  s.opening = r.opening;
  s.personal = r.byPerson;
  r.replaces = r.replaces.endedSession ? r.replaces : [self windowLeftFor:r];
  s.predecessor = r.replaces.endedSession;
  r.session = s;
  [self prepareWindowOf:r];
  __weak SRServer *weakSelf = self;
  __weak SRRequest *weakRequest = r;
  __weak SRSession *weakSession = s;
  s.onWindowClose = ^{
    [weakSelf appsChanged];
    dispatch_async(dispatch_get_main_queue(), ^{   // the window is still closing, and the session has it
      [weakSelf forgetWindowOf:weakSession];
    });
  };
  s.onExit = ^(SRSession *session, int status) {
    [weakSelf finish:r status:status];
  };
  if (![SRIsolation wantedBy:r.env]) {   // a template's forks are in no sandbox
    s.templateForHelper = ^(NSArray<NSString *> *argv, NSArray<NSString *> *env, void (^launch)(SRTemplate *)) {
      SRServer *me = weakSelf;
      [me->_helperTemplates templateForArgv:argv env:env bootstrap:^mach_port_t {
        return [me newNamespaceIn:me->_simns[r.runtimeRoot] container:nil];
      } then:launch];
    };
  }
  if (r.mac) {
    s.choose = ^(NSDictionary *asked, void (^answer)(NSDictionary *)) {
      SRDocumentPickerHost *picker = weakSelf.docPicker;
      if (asked) {
        [picker choose:asked forPid:weakSession.pid answer:^(NSDictionary *reply) {
          answer(reply[@"paths"] ? @{ @"paths": reply[@"paths"], @"tokens": [SRIsolation tokensForMacAppToUse:reply[@"paths"]] } : reply);
        }];
      } else {
        [picker cancelForPid:weakSession.pid];
      }
    };
  }
  s.onReady = ^(SRSession *session) {
    weakRequest.replaces = nil;
    [weakSelf appsChanged];
  };
  return s;
}

// Starts the app of `r`, which has its session. Why it can't, or nil.
- (NSString *)spawn:(SRRequest *)r from:(SRTemplate *)launchTemplate {
  NSString *err = nil;
  mach_port_t ns = [self newNamespaceIn:_simns[r.runtimeRoot] container:SRContainerOf(r)];
  int fds[3] = { r.fd0, r.fd1, r.fd2 };
  NSString *exe = r.argv.firstObject;
  [self willUseContainerOf:r];
  NSArray<NSString *> *argv = r.argv, *env = [self appEnvironmentFrom:r.env executable:exe profile:r.profile];
  if (r.appPath) {
    SRCopySchemeStore(r.appPath, SRContainerOf(r));
  }
  if ([SRIsolation wantedBy:env]) {
    NSMutableArray *confined = [env mutableCopy];
    argv = [SRIsolation isolate:argv home:SRContainerOf(r)
                         shared:[SREnvironment dataDirectory]
                          files:[r.pickPresets ?: @[] arrayByAddingObjectsFromArray:r.writable ?: @[]] env:confined];
    env = confined;
  }
  BOOL ok = ns && [r.session spawnArgv:argv env:env cwd:r.appPath ? @"/" : r.cwd bootstrap:ns fds:fds from:launchTemplate error:&err];
  if (ns) {
    mach_port_deallocate(mach_task_self(), ns);   // the app holds its own send right; simns frees the namespace after it
  }
  if (ok && !r.headless) {
    [_pasteboard setPid:r.session.pid has:SRPasteboardsShared];
  }
  return ok ? nil : err ?: @"The SkyRoom helper (simns) did not respond.";
}

- (void)forgetWindowOf:(SRSession *)s {
  for (SRRequest *r in _runs.ended) {
    if (r.endedSession == s) {
      r.endedSession = nil;
    }
  }
}

- (void)finish:(SRRequest *)r status:(int)status {
  if (r.session.leftBecause) {
    LOG(@"%@ (pid %d) was killed and is still there: %@", r.title, r.pid, r.session.leftBecause);
  } else {
    LOG(@"%@ (pid %d) exited, status %d", r.title, r.pid, status);
  }
  [_pasteboard forgetPid:r.pid];
  [self didUseContainerOf:r];
  r.wasQuit = r.session.terminated;
  if (r.session.expired) {
    r.endedBecause = @"its background time was up and it still held a background task";
  }
  if (!r.endedBecause && [SRCrash isCrash:status asked:r.wasQuit]) {
    r.crash = [SRCrash new];
    r.crash.title = r.session.title;
    r.crash.bundleID = r.bundleID;
    r.crash.executable = r.argv.firstObject;
    r.crash.logPath = r.logPath;
    r.crash.pid = r.pid;
    r.crash.status = status;
    [r.crash explain];
  }
  [self recordPictureOf:r];
  BOOL relaunches = r.session.keepsWindow;
  [r didExit:status];
  [_docPicker cancelForPid:r.pid];
  [_runs move:r to:SRRunEnded];
  [self record:r];
  SRStateView *card = nil;
  if (r.wasQuit && !relaunches) {
    [r.endedSession closeWindow];
  } else if (r.endedSession && !relaunches) {
    [self showEndOf:r];
    card = r.endedSession.stateView;
  }
  void (^answer)(void) = ^{
    if (r.crash) {
      [self record:r];
      if (card && r.endedSession.stateView == card) {
        [self showEndOf:r];
      }
      LOG(@"%@", r.crash.text);
      [r.client send:@{ @"crash": r.crash.text, @"hasReport": @(r.crash.details[@"report"] != nil) }];
    }
    [self endMac:r];
    [r.client finish:@{ @"exit": @(status) }];
    r.client = nil;
  };
  if (r.crash) {
    [r.crash whenExplained:answer];
  } else {
    answer();
  }
  [self updateQuitItem:NSApp.keyWindow];
  [self appsChanged];
  [self scheduleIdleCheck];
}
@end
