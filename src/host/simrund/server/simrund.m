// The SimRun server (macOS, AppKit): `SimRun --serve`, which simrun and the interface start on demand. SimRun without it is
// the interface (interface/interface.h).
//
// One process owns every app window, one set of host-side "sim2host" services (IOSurface, Metal, the
// Mac pasteboard, file panels, motion sensors) and a `simns --serve` per iOS runtime in use (the launchd_sim stand-in, which also runs that runtime's
// shared sim daemons): SimRun's own runtime's from the start, another runtime's once an app launched on it needs it.
// Each iOS app is still its own process: it gets a private simns namespace layered over the global one of its
// runtime's simns and a window (SRSession). Its clients come on the Unix socket (simrund_proto.h).
//
// It is in the Dock only while it has a window open, and exits after SIMRUND_IDLE seconds (default 3600, 0 = never) without
// apps and windows. A person's Quit closes the windows, and the apps go on.
#import "server.h"

void SRLog(NSString *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  fprintf(stderr, "[simrund] %s\n", s.UTF8String);
}

@implementation SRRequest {
  NSMutableArray<dispatch_block_t> *_afterExit;
  NSDate *_lastUsed;
  NSString *_identifier;
  pid_t _pid;
}
- (pid_t)pid {
  return _session ? _session.pid : _pid;
}
- (NSString *)owner {
  return SRString(_request, @"owner");
}
- (BOOL)byPerson {
  return SRIsPerson(self.owner);
}
- (NSDate *)lastUsed {
  return [_lastUsed laterDate:_session.lastInput ?: _lastUsed];
}
- (void)setLastUsed:(NSDate *)date {
  _lastUsed = date;
}
- (void)askedFor {
  _lastUsed = _lastAsked = [NSDate date];
}
- (NSString *)identifier {   // found once: its bundle may be gone while it runs, or later (a clean build)
  return _identifier = _identifier ?: [SREnvironment containerIdentifierForExecutable:_argv.firstObject];
}
- (void)afterExit:(dispatch_block_t)block {
  if (_exitStatus) {
    block();
    return;
  }
  _afterExit = _afterExit ?: [NSMutableArray array];
  [_afterExit addObject:[block copy]];
}
- (void)giveUp:(NSString *)why {
  if (_session) {
    [_session terminate];
  } else {
    _problem = why;
  }
}
- (void)closeOutput {
  for (NSNumber *fd in @[ @(_fd0), @(_fd1), @(_fd2) ]) {
    if (fd.intValue >= 0) {
      close(fd.intValue);
    }
  }
  _fd0 = _fd1 = _fd2 = -1;
}
- (void)didExit:(int)status {
  _exitStatus = @(status);
  _pid = _session.pid;
  _lastUsed = self.lastUsed;
  if (_session.windowOpen) {
    _endedSession = _session;
  } else {
    _endedSession = _replaces.endedSession;
    _replaces.endedSession = nil;
  }
  _replaces = nil;
  _session = nil;
  NSArray *blocks = _afterExit;
  _afterExit = nil;
  for (dispatch_block_t b in blocks) {
    b();
  }
}
- (instancetype)init {
  if ((self = [super init])) {
    _fd0 = _fd1 = _fd2 = -1;
    _started = _lastUsed = [NSDate date];
    _launchID = NSUUID.UUID.UUIDString;
  }
  return self;
}
@end

@implementation SRSimns
@end

@implementation SRServer

- (instancetype)init {
  if ((self = [super init])) {
    _listenFd = -1;
    _preparing = [NSMutableArray array];
    _pending = [NSMutableArray array];
    _active = [NSMutableArray array];
    _ended = [NSMutableArray array];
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
  // SIMRUN_DEBUG_STALL=<ms> (testing): block the main thread for that long every 100 ms, as a busy UI would
  double stall = getenv("SIMRUN_DEBUG_STALL") ? atof(getenv("SIMRUN_DEBUG_STALL")) : 0;
  if (stall > 0) {
    [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) {
      usleep((useconds_t)(stall * 1000));
    }];
  }
  signal(SIGTERM, SIG_IGN);
  signal(SIGPIPE, SIG_IGN);
  _sigSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(_sigSource, ^{
    [self end];
  });
  dispatch_resume(_sigSource);

  if (![SREnvironment runtimeRoot]) {
    LOG(@"no iOS Simulator runtime found");
    exit(1);
  }
  if (![self startListening]) {
    exit(0);
  }
  LOG(@"runtime %@", [SRRuntime runtimeAtRoot:SREnvironment.runtimeRoot].name ?: SREnvironment.runtimeRoot);
  if (![self simnsForRoot:SREnvironment.runtimeRoot]) {
    LOG(@"cannot start simns");
    exit(1);
  }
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
  for (SRRequest *r in [self runningInstances]) {
    r.endedBecause = @"SimRun was stopped";
    [self record:r];
  }
  [self flushRecords];
  for (SRRequest *r in [_active copy]) {
    [r.client send:@{ @"error": @"SimRun quit" }];
    [r.client flush];
    [r.session terminate];
  }
  for (SRRequest *r in _active) {
    if (r.session.pid > 0) {
      kill(r.session.pid, SIGKILL);   // no time for the SIGTERM grace period
    }
  }
  [_templates removeAll];
  [_helperTemplates removeAll];
  for (SRSimns *ns in _simns.allValues) {
    if (ns.pid > 0) {
      kill(ns.pid, SIGTERM);
    }
  }
  if (_listenFd >= 0 && _socketPath) {
    unlink(_socketPath.fileSystemRepresentation);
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
// Quits apps nobody has used for SIMRUN_APP_IDLE seconds (default 1800, 0 = never): an agent that is done, or gone, often
// forgets to, and so does a person who has closed the window. Not under the eyes of someone who watches, nor within 5
// minutes after; and an app whose `simrun run` still waits for it ends with that.
- (void)quitUnusedApps {
  const char *e = getenv("SIMRUN_APP_IDLE");
  double limit = e ? atof(e) : 1800;
  if (limit <= 0) {
    return;
  }
  [NSTimer scheduledTimerWithTimeInterval:MIN(limit / 4, 60) repeats:YES block:^(NSTimer *t) {
    if (!e && !SRIsOn(SRQuitUnusedKey)) {
      return;
    }
    for (SRRequest *r in [self runningInstances]) {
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
- (BOOL)hasRuns {
  return _active.count || _pending.count || _preparing.count;
}
- (BOOL)inUse {
  NSMutableArray *windows = [self.openWindows mutableCopy];
  for (SRRequest *r in _ended) {
    [windows removeObject:r.endedSession.window];
  }
  return self.hasRuns || windows.count;
}
- (BOOL)isNeeded {
  return self.hasRuns || self.openWindows.count;
}
- (void)scheduleIdleCheck {
  [_idleTimer invalidate];
  _idleTimer = nil;
  const char *e = getenv("SIMRUND_IDLE");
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
  [client finish:@{ @"pid": @(getpid()), @"runtime": [SRRuntime runtimeAtRoot:SREnvironment.runtimeRoot].name ?: SREnvironment.runtimeRoot ?: @"",
                    @"instances": @([self runningInstances].count), @"protocol": @SIMRUND_PROTOCOL }];
}
- (void)stopRequest:(NSDictionary *)d client:(SRClient *)client {
  [client finish:@{ @"ok": @YES }];
  [client flush];
  LOG(@"stopped by a client");
  [self end];
}
- (void)retireRequest:(NSDictionary *)d client:(SRClient *)client {
  if (self.inUse) {
    [client finish:SRError(@"in_use", @"SimRun is in use")];
    return;
  }
  [self stopRequest:d client:client];
}
@end
