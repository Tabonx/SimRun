// The SkyRoom server (macOS, AppKit): `SkyRoom --serve`, which skyroom and the interface start on demand. SkyRoom without it is
// the interface (interface/interface.h).
//
// One process owns every app window, one set of host-side "sim2host" services (IOSurface, Metal, the
// Mac pasteboard, file panels, motion sensors) and a `simns --serve` per iOS runtime in use (the launchd_sim stand-in, which also runs that runtime's
// shared sim daemons): SkyRoom's own runtime's from the start, another runtime's once an app launched on it needs it.
// Each iOS app is still its own process: it gets a private simns namespace layered over the global one of its
// runtime's simns and a window (SRSession). Its clients come on the Unix socket (skyroomd_proto.h).
//
// It is in the Dock only while it has a window open, and exits after SKYROOMD_IDLE seconds (default 3600, 0 = never) without
// apps and windows. A person's Quit closes the windows, and the apps go on.
#import "server.h"
#import "apps/maccopy.h"

void SRLog(NSString *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  fprintf(stderr, "[skyroomd] %s\n", s.UTF8String);
}

@implementation SRSimns
@end

@implementation SRServer

- (instancetype)init {
  if ((self = [super init])) {
    _listenFd = -1;
    _runs = [SRLaunches new];
    _simns = [NSMutableDictionary dictionary];
    _templates = [[SRTemplates alloc] initWithMost:4];
    _helperTemplates = [[SRTemplates alloc] initWithMost:8];
  }
  return self;
}

// ---------------------------------------------------------------- app lifecycle
- (void)applicationWillFinishLaunching:(NSNotification *)n {
  [self buildMenus];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowWillClose:) name:NSWindowWillCloseNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(controlChanged:) name:SRSessionControlDidChangeNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(conditionsChanged:) name:SRSessionConditionsDidChangeNotification object:nil];
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
  // SKYROOM_DEBUG_STALL=<ms> (testing): block the main thread for that long every 100 ms, as a busy UI would
  double stall = getenv("SKYROOM_DEBUG_STALL") ? atof(getenv("SKYROOM_DEBUG_STALL")) : 0;
  if (stall > 0) {
    [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) {
      usleep((useconds_t)(stall * 1000));
    }];
  }
  signal(SIGTERM, SIG_IGN);
  signal(SIGPIPE, SIG_IGN);
  _sigSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(_sigSource, ^{
    LOG(@"stopped by SIGTERM");
    [self end];
  });
  dispatch_resume(_sigSource);

  if (![self startListening]) {
    exit(0);
  }
  [NSFileManager.defaultManager removeItemAtPath:SREnvironment.misfitsDirectory error:nil];   // another SkyRoom may have told them
  [NSFileManager.defaultManager createDirectoryAtPath:SREnvironment.misfitsDirectory withIntermediateDirectories:YES attributes:nil error:nil];
  SRRuntime *runtime = SREnvironment.defaultRuntime;
  LOG(@"runtime %@", runtime.name ?: @"none found: only macOS apps run");
  if (runtime && ![self simnsForRoot:runtime.root]) {
    LOG(@"cannot start simns");
    exit(1);
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    SRDeleteMacRunsLeftBehind();
  });
  [self scheduleIdleCheck];
  [self quitUnusedApps];
  [self deleteUnusedProfiles];
  [self deleteOldCaches];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {   // Dock icon click
  if (!self.openWindows.count) {
    SROpenInterface(@[]);
  }
  return YES;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a {
  return NO;
}
// Logging out ends it, as a client's `stop` does; its Dock icon, the app switcher and a quit of all apps don't.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
  NSAppleEventDescriptor *why = [NSAppleEventManager.sharedAppleEventManager.currentAppleEvent attributeDescriptorForKeyword:kAEQuitReason];
  if (_ending || (why && why.typeCodeValue != kAEQuitAll && why.enumCodeValue != kAEQuitAll)) {
    return NSTerminateNow;
  }
  [self closeWindows];
  return NSTerminateCancel;
}
- (void)applicationWillTerminate:(NSNotification *)n {
  [self stopListening];
  for (SRRequest *r in _runs.running) {
    r.endedBecause = @"SkyRoom was stopped";
    [self record:r];
  }
  [self flushRecords];
  for (SRRequest *r in _runs.running) {
    [r.client send:@{ @"error": @"SkyRoom quit" }];
    [r.client flush];
    [r.session terminate];
  }
  for (SRRequest *r in _runs.running) {
    kill(r.pid, SIGKILL);   // no time for the SIGTERM grace period
    SRDeleteMacRun(r.macFolder);
  }
  [_templates removeAll];
  [_helperTemplates removeAll];
  for (SRSimns *ns in _simns.allValues) {
    if (ns.pid > 0) {
      kill(ns.pid, SIGTERM);
    }
  }
}

// SIGTERM to the simns-spawned daemons with this process name; waits up to 1 s for them, then SIGKILL. (They are
// simns's children: once exited they stay zombies until simns reaps them at the next lookup.)
static BOOL ProcessGone(pid_t pid) {
  struct proc_bsdinfo bi;
  return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bi, sizeof bi) != sizeof bi || bi.pbi_status == SZOMB;
}
- (void)stopSimDaemonsNamed:(NSString *)name {
  NSMutableArray<NSNumber *> *pids = [NSMutableArray array];
  for (SRSimns *ns in _simns.allValues) {
    if (ns.pid <= 0) {
      continue;
    }
    pid_t kids[512];
    int n = proc_listchildpids(ns.pid, kids, sizeof kids);
    for (int i = 0; i < n && i < (int)(sizeof kids / sizeof *kids); i++) {
      char buf[64] = {0};
      if (proc_name(kids[i], buf, sizeof buf) > 0 && [@(buf) isEqualToString:name] && kill(kids[i], SIGTERM) == 0) {
        [pids addObject:@(kids[i])];
      }
    }
  }
  for (int t = 0; t < 50 && pids.count; t++) {
    usleep(20000);
    for (NSNumber *p in [pids copy]) {
      if (ProcessGone(p.intValue)) {
        [pids removeObject:p];
      }
    }
  }
  for (NSNumber *p in pids) {
    kill(p.intValue, SIGKILL);
  }
}

// ---------------------------------------------------------------- apps left behind
// Quits apps nobody has used for SKYROOM_APP_IDLE seconds (default 1800, 0 = never): an agent that is done, or gone, often
// forgets to, and so does a person who has closed the window. Not under the eyes of someone who watches, nor within 5
// minutes after; and an app whose `skyroom run` still waits for it ends with that.
- (void)quitUnusedApps {
  const char *e = getenv("SKYROOM_APP_IDLE");
  double limit = e ? atof(e) : 1800;
  if (limit <= 0) {
    return;
  }
  [NSTimer scheduledTimerWithTimeInterval:MIN(limit / 4, 60) repeats:YES block:^(NSTimer *t) {
    if (!e && !SRIsOn(SRQuitUnusedKey)) {
      return;
    }
    for (SRRequest *r in _runs.running) {
      if (r.session.runsScript || r.inspectors) {
        [r askedFor];
      } else if (!r.session.usable) {
        r.lastUsed = [NSDate date];
      }
      double unused = -r.lastUsed.timeIntervalSinceNow, unwatched = -(r.session.lastWatched ?: NSDate.distantPast).timeIntervalSinceNow;
      if (!r.client && !r.endedBecause && unused >= limit && unwatched >= MIN(limit, 300)) {
        r.endedBecause = [NSString stringWithFormat:@"nobody had used it for %@", unused < 120 ? [NSString stringWithFormat:@"%.0f s", unused] : [NSString stringWithFormat:@"%.0f min", unused / 60]];
        LOG(@"quitting %@ (pid %d): %@", r.title, r.pid, r.endedBecause);
        [r.session terminate];
      }
    }
  }];
}

// ---------------------------------------------------------------- windows
- (NSArray<NSWindow *> *)openWindows {
  NSMutableArray *open = [NSMutableArray array];
  for (NSWindow *w in NSApp.windows) {
    if (![w isKindOfClass:NSPanel.class] && (w.styleMask & NSWindowStyleMaskTitled) && (w.visible || w.miniaturized || [_hidden containsObject:w])) {
      [open addObject:w];
    }
  }
  return open;
}
- (void)closeWindows {
  for (SRRequest *r in self.requestsWithWindow) {
    [r.session ?: r.endedSession closeWindow];
  }
  for (NSWindow *w in self.openWindows) {
    if (w.attachedSheet) {
      [w endSheet:w.attachedSheet];
    }
    [w close];
  }
}
- (void)applicationWillHide:(NSNotification *)n {
  _hidden = [NSHashTable weakObjectsHashTable];
  for (NSWindow *w in self.openWindows) {
    [_hidden addObject:w];
  }
}
- (void)applicationDidUnhide:(NSNotification *)n {
  _hidden = nil;
}
- (void)windowWillClose:(NSNotification *)n {
  [_hidden removeObject:n.object];
  dispatch_async(dispatch_get_main_queue(), ^{
    [self updateDockIcon];   // while it is in the Dock, which keeps the icon else
    if (!self.openWindows.count) {
      NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
    }
    [self scheduleIdleCheck];
  });
}

// ---------------------------------------------------------------- idle exit
- (BOOL)inUse {
  NSMutableArray *windows = [self.openWindows mutableCopy];
  for (SRRequest *r in _runs.ended) {
    [windows removeObject:r.endedSession.window];
  }
  return _runs.busy || windows.count;
}
- (BOOL)isNeeded {
  return _runs.busy || self.openWindows.count;
}
- (void)scheduleIdleCheck {
  [_idleTimer invalidate];
  _idleTimer = nil;
  const char *e = getenv("SKYROOMD_IDLE");
  double idle = e ? atof(e) : 3600;
  if (idle <= 0 || self.isNeeded) {
    return;
  }
  _idleTimer = [NSTimer scheduledTimerWithTimeInterval:idle repeats:NO block:^(NSTimer *t) {
    if (!self.isNeeded) {   // else the end of that schedules it again
      LOG(@"idle for %.0f s, exiting", idle);
      [self end];
    }
  }];
}
- (void)end {
  _ending = YES;
  [self closeWindows];   // AppKit doesn't quit under a sheet
  [NSApp terminate:nil];
}

- (void)statusRequest:(NSDictionary *)d client:(SRClient *)client {
  NSMutableDictionary *misfits = [NSMutableDictionary dictionary];
  for (NSString *system in [NSFileManager.defaultManager contentsOfDirectoryAtPath:SREnvironment.misfitsDirectory error:nil]) {
    misfits[system] = [SREnvironment misfitsIn:system];
  }
  [client finish:@{ @"pid": @(getpid()), @"runtime": [SRRuntime runtimeAtRoot:SREnvironment.runtimeRoot].name ?: SREnvironment.runtimeRoot ?: @"",
                    @"instances": @(_runs.running.count), @"misfits": misfits, @"protocol": @SKYROOMD_PROTOCOL }];
}
- (void)stopRequest:(NSDictionary *)d client:(SRClient *)client {
  [self stopListening];
  [client finish:@{ @"ok": @YES }];
  [client flush];
  LOG(@"stopped by a client");
  [self end];
}
- (void)retireRequest:(NSDictionary *)d client:(SRClient *)client {
  if (self.inUse) {
    [client finish:SRError(@"in_use", @"SkyRoom is in use")];
    return;
  }
  [self stopRequest:d client:client];
}
@end
