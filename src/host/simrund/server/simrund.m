// SimRun.app / simrund — the SimRun host process (macOS, AppKit).
//
// One process owns the launcher, every app window, one set of host-side "sim2host" services (IOSurface, Metal, the
// Mac pasteboard, file panels, motion sensors) and a `simns --serve` per iOS runtime in use (the launchd_sim stand-in, which also runs that runtime's
// shared sim daemons): SimRun's own runtime's from the start, another runtime's once an app launched on it needs it.
// Each iOS app is still its own process: it gets a private simns namespace layered over the global one of its
// runtime's simns and a window (SRSession).
//
//   SimRun [app.app ...]         GUI: the launcher window (drop .app bundles to add + launch them); also serves
//                                `simrun` clients on the Unix socket (simrund_proto.h). If another instance already
//                                serves the socket, it is asked to show its launcher (and open the given apps) and this
//                                one exits.
//   SimRun --serve               headless server for `simrun` clients (simrun starts it on demand); shows the launcher
//                                when asked.
//
// However it was started, it is in the Dock only while it has a window open, and exits after SIMRUND_IDLE seconds (default
// 600, 0 = never) without apps and windows. A person's Quit closes the windows, and the apps go on.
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
- (void)didExit:(int)status {
  _exitStatus = @(status);
  _pid = _session.pid;
  _logPath = _logPath ?: _session.logPath;
  _lastUsed = self.lastUsed;
  _endedSession = _session.windowOpen ? _session : nil;
  _session = nil;
  NSArray *blocks = _afterExit;
  _afterExit = nil;
  for (dispatch_block_t b in blocks) {
    b();
  }
}
- (instancetype)init {
  if ((self = [super init])) {
    _fd0 = _fd1 = _fd2 = _captureFD = -1;
    _started = _lastUsed = [NSDate date];
    _launchID = NSUUID.UUID.UUIDString;
  }
  return self;
}
@end

@implementation SRSimns
@end

@implementation SRServer

- (instancetype)initWithMode:(SRMode)mode args:(NSArray<NSString *> *)args {
  if ((self = [super init])) {
    _mode = mode;
    _args = args;
    _listenFd = -1;
    _preparing = [NSMutableArray array];
    _pending = [NSMutableArray array];
    _active = [NSMutableArray array];
    _ended = [NSMutableArray array];
    _openAtLaunch = [NSMutableArray array];
    _simns = [NSMutableDictionary dictionary];
    _templates = [[SRTemplates alloc] initWithMost:4];
    _helperTemplates = [[SRTemplates alloc] initWithMost:8];
    if (mode == SRModeGUI) {
      [_openAtLaunch addObjectsFromArray:args];
    }
    _launcher = [[SRLauncher alloc] initWithDelegate:self];
  }
  return self;
}

// ---------------------------------------------------------------- app lifecycle
- (void)applicationWillFinishLaunching:(NSNotification *)n {
  [self buildMenus];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowWillClose:) name:NSWindowWillCloseNotification object:nil];
}

- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {   // Dock drop, "Open With", `open -a SimRun x.app`
  NSMutableArray *paths = [NSMutableArray array];
  for (NSURL *u in urls) {
    if (u.isFileURL) {
      [paths addObject:u.path];
    }
  }
  if (!_launched) {
    [_openAtLaunch addObjectsFromArray:paths];
    return;
  }
  [_launcher openPaths:paths];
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
    if (_mode == SRModeGUI) {
      NSAlert *al = [NSAlert new];
      al.messageText = @"No iOS Simulator runtime found";
      al.informativeText = @"Install an iOS Simulator runtime in Xcode (Settings ▸ Components), then open SimRun again.";
      [al runModal];
    }
    LOG(@"no iOS Simulator runtime found");
    exit(1);
  }
  if (![self startListening]) {
    if (_mode == SRModeGUI) {
      [self forwardToRunningInstance];   // another instance serves: hand over and quit
    }
    exit(0);
  }
  LOG(@"runtime %@", [SRRuntime runtimeAtRoot:SREnvironment.runtimeRoot].name ?: SREnvironment.runtimeRoot);
  if (![self simnsForRoot:SREnvironment.runtimeRoot]) {
    LOG(@"cannot start simns");
    exit(1);
  }
  _launched = YES;
  __weak SRServer *weakSelf = self;
  _remote = [[SRRemoteControl alloc] initWithSessions:^NSArray<SRSession *> *{
    NSMutableArray *list = [NSMutableArray array];
    for (SRRequest *r in [weakSelf runningInstances]) {
      if (r.session) {
        [list addObject:r.session];
      }
    }
    return list;
  }];
  // SimRun ▸ Remote Control says how many viewers there are
  _remote.onChange = ^{
    SRServer *me = weakSelf;
    if (!me) {
      return;
    }
    NSUInteger n = me->_remote.enabled ? me->_remote.viewerCount : 0;
    me->_remoteItem.title = n ? [NSString stringWithFormat:@"Remote Control (%lu viewer%s)", (unsigned long)n, n == 1 ? "" : "s"] : @"Remote Control";
  };
  if (!getenv("SIMRUND_SOCKET")) {   // a SimRun beside the user's, whose settings it shares, leaves the port to that one
    [_remote startIfEnabled];
  }

  if (_mode == SRModeGUI) {
    [_launcher show];
    if (_openAtLaunch.count) {
      [_launcher openPaths:_openAtLaunch];
    }
    [_openAtLaunch removeAllObjects];
  }
  [self scheduleIdleCheck];
  [self quitUnusedApps];
  [self deleteUnusedProfiles];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {   // Dock icon click
  if (!visible) {
    [_launcher show];
  }
  return YES;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a {
  return NO;
}
// Logging out ends it, as a client's `stop` does; ⌥⌘Q, its Dock icon, the app switcher and a quit of all apps don't.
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

// ---------------------------------------------------------------- SRLauncherDelegate
// The launcher runs an app in any of its profiles, one instance per profile from here (simrun clients may start more).
- (SRRequest *)requestForApp:(SRAppInfo *)app profile:(NSString *)profile {
  for (SRRequest *r in _active) {
    if ([r.appPath isEqualToString:app.path] && SameProfile(r.profile, profile)) {
      return r;
    }
  }
  for (SRRequest *r in _pending) {
    if ([r.appPath isEqualToString:app.path] && SameProfile(r.profile, profile)) {
      return r;
    }
  }
  for (SRRequest *r in _preparing) {
    if ([r.appPath isEqualToString:app.path] && SameProfile(r.profile, profile)) {
      return r;
    }
  }
  return nil;
}
- (SRAppState)stateForApp:(SRAppInfo *)app profile:(NSString *)profile {
  SRRequest *r = [self requestForApp:app profile:profile];
  if (!r) {
    return SRAppStateStopped;
  }
  return r.session.isReady ? SRAppStateRunning : SRAppStateLaunching;
}
- (NSDictionary<NSString *, NSArray<NSNumber *> *> *)instancesOfApp:(SRAppInfo *)app {
  NSMutableDictionary<NSString *, NSMutableArray *> *out = [NSMutableDictionary dictionary];
  for (SRRequest *r in _active) {
    if (r.session.pid <= 0 || ![r.appPath isEqualToString:app.path]) {
      continue;
    }
    NSString *p = r.profile ?: @"default";
    if (!out[p]) {
      out[p] = [NSMutableArray array];
    }
    [out[p] addObject:@(r.session.pid)];
  }
  return out;
}
- (void)quitApp:(SRAppInfo *)app profile:(NSString *)profile {
  [[self requestForApp:app profile:profile].session terminate];
}
- (void)showLogForApp:(SRAppInfo *)app profile:(NSString *)profile {
  [[self requestForApp:app profile:profile].session showLog];
}

- (void)resetDataForApp:(SRAppInfo *)app profile:(NSString *)profile {
  if ([self requestForApp:app profile:profile]) {
    return;   // running: it would recreate what we delete
  }
  NSString *ident = [SREnvironment containerIdentifierForExecutable:app.executablePath];
  [self deleteContainerOf:ident profile:profile];
  if (profile) {
    [SREnvironment createContainerForIdentifier:ident profile:profile];   // empty: the profile stays
  }
}

- (void)deleteProfile:(NSString *)profile ofApp:(SRAppInfo *)app {
  if (!profile || [self requestForApp:app profile:profile]) {
    return;
  }
  [self deleteContainerOf:[SREnvironment containerIdentifierForExecutable:app.executablePath] profile:profile];
  [SRLaunchOptions removeOptionsForAppAtPath:app.path profile:profile];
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

- (void)launchApp:(SRAppInfo *)app profile:(NSString *)profile {
  SRRequest *running = [self requestForApp:app profile:profile];
  if (running) {
    [running.session openWindow:SROpeningFront];
  } else {
    [self launchApp:app profile:profile replacing:nil];
  }
}
- (void)relaunchApp:(SRAppInfo *)app profile:(NSString *)profile {
  SRRequest *r = [self requestForApp:app profile:profile];
  if (r.session) {   // else it isn't running, or still waits for its simns
    [self start:r.request replacing:r opening:SROpeningFront];
  } else {
    [self launchApp:app profile:profile];
  }
}
- (void)relaunchAppWithItsOptions:(SRAppInfo *)app profile:(NSString *)profile {
  SRRequest *r = [self requestForApp:app profile:profile];
  if (r.session) {
    [self launchApp:app profile:profile replacing:r];
  } else {
    [self launchApp:app profile:profile];
  }
}

// Why an app can't run as its launch options say, or nil.
static NSString *ProblemWithOptions(SRLaunchOptions *o, SRAppInfo *app) {
  SRRuntime *rt = [SREnvironment defaultRuntimeForPlatform:app.platform];
  if (!rt) {
    return [NSString stringWithFormat:@"It is a %@ app, and no %@ Simulator runtime is installed. Install one in Xcode ▸ Settings ▸ Components.",
                                      app.platform, app.platform];
  }
  rt = o.runtimeBuild ? [SREnvironment installedRuntimeWithBuild:o.runtimeBuild] : rt;
  if (![rt.platform isEqualToString:app.platform]) {
    return [NSString stringWithFormat:@"It is set to run on %@ runtime %@, which isn't installed. Choose another runtime in its Launch Options (in the launcher).",
                                      app.platform, o.runtimeBuild];
  }
  if (o.deviceType && ![SREnvironment deviceTypeWithIdentifier:o.deviceType runtime:rt]) {
    return [NSString stringWithFormat:@"It is set to run as device type %@, which %@ doesn't support. Choose another device in its Launch Options (in the launcher).",
                                      o.deviceType, rt.name];
  }
  return nil;
}

// With the app's launch options (Launch With…).
- (void)launchApp:(SRAppInfo *)app profile:(NSString *)profile replacing:(SRRequest *)before {
  SRLaunchOptions *o = [SRLaunchOptions optionsForAppAtPath:app.path profile:profile];
  NSString *problem = ProblemWithOptions(o, app);
  if (problem) {
    SRRequest *r = [SRRequest new];
    r.title = app.name;
    r.opening = SROpeningFront;
    [self couldNotStart:r because:problem told:NO];
    return;
  }
  NSMutableDictionary *d = [@{ @"argv": [@[ app.path ] arrayByAddingObjectsFromArray:o.launchArguments], @"env": [SREnvironment processEnvironment],
                               @"variables": o.environmentVariables, @"withWatchApp": @(o.runsWatchApp), @"owner": SR_OWN } mutableCopy];
  d[@"profile"] = profile;
  d[@"runtime"] = o.runtimeBuild;
  d[@"device"] = o.deviceType;
  d[@"insert"] = NSProcessInfo.processInfo.environment[@"SIMAPP_EXTRA_INSERT"];
  [self start:d replacing:before opening:SROpeningFront];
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
- (void)scheduleIdleCheck {
  [_idleTimer invalidate];
  _idleTimer = nil;
  const char *e = getenv("SIMRUND_IDLE");
  double idle = e ? atof(e) : 600;
  if (idle <= 0 || self.hasRuns || self.openWindows.count) {
    return;
  }
  _idleTimer = [NSTimer scheduledTimerWithTimeInterval:idle repeats:NO block:^(NSTimer *t) {
    if (!self.hasRuns && !self.openWindows.count) {   // else the end of that schedules it again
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
@end

int main(int argc, char **argv) {
  @autoreleasepool {
    if (!strcmp(strrchr(argv[0], '/') ? strrchr(argv[0], '/') + 1 : argv[0], "simrun")) {
      fprintf(stderr, "simrun: this is the app, which the disk finds under both names; the command is %s\n",
              [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/simrun"].fileSystemRepresentation);
      return 2;
    }
    SRMode mode = SRModeGUI;
    NSMutableArray *rest = [NSMutableArray array];
    if (argc >= 2 && !strcmp(argv[1], "--serve")) {
      mode = SRModeServe;
    } else {
      for (int i = 1; i < argc; i++) {   // GUI: app bundles to open; skip LaunchServices/AppKit flags (-psn_…, -NSFoo YES)
      if (argv[i][0] == '-') {
        if (strncmp(argv[i], "-psn_", 5) && i + 1 < argc && argv[i + 1][0] != '-') {
          i++;
        }
      }
      else {
        [rest addObject:[@(argv[i]) stringByStandardizingPath]];
      }
      }
    }
    // After a crash AppKit asks whether to reopen windows, in a modal alert that a headless server shows no one and
    // waits on forever (simrun then can't connect). -ApplePersistenceIgnoreState YES, as if passed on the command line.
    if (mode == SRModeServe) {   // added to the -Key value arguments there are (tests pass settings that way)
      NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
      NSMutableDictionary *args = [[d volatileDomainForName:NSArgumentDomain] mutableCopy] ?: [NSMutableDictionary dictionary];
      args[@"ApplePersistenceIgnoreState"] = @YES;
      [d setVolatileDomain:args forName:NSArgumentDomain];
    }
    NSApplication *app = [NSApplication sharedApplication];
    // --serve: an accessory app (no Dock icon, no menu bar, never activated) until a window is shown, when the window's
    // owner (SRSession, SRLauncher) makes it a regular one
    app.activationPolicy = mode == SRModeServe ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular;
    SRServer *server = [[SRServer alloc] initWithMode:mode args:rest];
    app.delegate = server;
    [app run];
  }
}
