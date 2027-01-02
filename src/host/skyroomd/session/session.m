// session.m — window + framebuffer + input for one sim app (see session.h).
#import "session.h"
#import "private.h"
#import "inputview.h"
#import "layerstream.h"
#import "screenshot.h"
#import "device/environment.h"
#import "scriptrun.h"
#import "spawn.h"
#import "template.h"
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurface.h>
#import <CoreMedia/CoreMedia.h>
#include <sys/wait.h>
#include <sys/proc.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <mach/notify.h>
#include "protocol.h"
#include "template_proto.h"
#import "mirrorwindow.h"
#import "stateview.h"
#import "inspector/inspector.h"
#import "inspector/layermirror.h"
#import "window.h"

// ---------------------------------------------------------------- session
extern int fileport_makefd(mach_port_t port);

NSNotificationName const SRSessionControlDidChangeNotification = @"SRSessionControlDidChange";
NSNotificationName const SRSessionConditionsDidChangeNotification = @"SRSessionConditionsDidChange";
// By place name: { x, top: of the screen, scale }
static NSString *const kPlaces = @"SRRunWindows";
static const NSTimeInterval kLate = 5;
static const NSTimeInterval kKilled = 0.5, kStuck = 5;   // after a SIGKILL: when most have ended, and when one that hasn't won't

static struct proc_bsdinfo Process(pid_t pid) {   // pid 0 once it has ended
  struct proc_bsdinfo info = { 0 };
  proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info);
  return info;
}
// Stopped by a debugger, which a SIGKILL doesn't end before that lets go.
static BOOL IsHeld(pid_t pid) {
  mach_port_t task = MACH_PORT_NULL;
  if (!(Process(pid).pbi_flags & PROC_FLAG_TRACED) || task_name_for_pid(mach_task_self(), pid, &task)) {
    return NO;
  }
  struct mach_task_basic_info info = { 0 };
  mach_msg_type_number_t n = MACH_TASK_BASIC_INFO_COUNT;
  task_info(task, MACH_TASK_BASIC_INFO, (task_info_t)&info, &n);
  mach_port_deallocate(mach_task_self(), task);
  return info.suspend_count > 0;   // at a breakpoint too, where the process counts as running
}
static NSString *WhyLeft(pid_t pid) {
  if (!IsHeld(pid)) {
    return @"the system doesn't end it";
  }
  uint32_t holder = Process(pid).pbi_ppid;
  struct proc_bsdinfo debugger = Process((pid_t)holder), its = Process((pid_t)debugger.pbi_ppid);   // debugserver, of lldb
  return [NSString stringWithFormat:@"%s (pid %u)%@ holds it, and it ends once that lets go", debugger.pbi_pid ? debugger.pbi_comm : "a debugger", holder,
                                    its.pbi_pid ? [NSString stringWithFormat:@" of %s (pid %u)", its.pbi_comm, its.pbi_pid] : @""];
}

@interface SRSession () <SRFrameDelegate>
@end

@implementation SRSession {
  SRView *_view;
  CALayer *_surfaceLayer;
  mach_port_t _port;
  dispatch_source_t _portSource;
  __weak SRTemplate *_launchTemplate;
  NSMutableDictionary<NSNumber *, id> *_surfaces;   // by ID; those not used for a second go
  NSMutableSet<NSNumber *> *_usedSurfaces;
  NSMutableSet<NSNumber *> *_helpers;
  NSArray<NSNumber *> *_stopped;   // while it is suspended
  BOOL _forgetting;
  NSSize _contentSize;
  BOOL _takesScripts;
  BOOL _ending;                        // its main thread has taken SR_MSG_APP_TERMINATE
  BOOL _late;                          // it has had its time to draw something
  BOOL _placed, _brought, _tookOver;   // the window has had a place; a person has brought it to the front, and taken over
  BOOL _attended;                      // as last told
  SRStateView *_stateView;
  NSMutableArray<dispatch_block_t> *_whenUsable;
  CFAbsoluteTime _spawnTime;
  uint32_t _shownSurfaceID, _shownChecksum;
  uint64_t _shownSince;   // SIMFB_CHECK diagnostics
  NSHashTable<SRScriptRun *> *_scripts;    // the latest ones
  NSMutableArray *_frameObservers;                                     // other viewers
  dispatch_group_t _readers;                                           // frame observers still reading a surface
  NSMutableDictionary<NSString *, id> *_conditions;
  NSMutableArray<dispatch_block_t> *_whenRead;   // the conditions
  BOOL _asked;                                   // for them
}

- (instancetype)initWithTitle:(NSString *)title screenSize:(NSSize)screenSize cornerRadius:(CGFloat)cornerRadius {
  if (!(self = [super init])) {
    return nil;
  }
  _title = [title copy];
  _keptOpen = -1;
  _surfaces = [NSMutableDictionary dictionary];
  _usedSurfaces = [NSMutableSet set];
  _helpers = [NSMutableSet set];
  _scripts = [NSHashTable weakObjectsHashTable];
  _frameObservers = [NSMutableArray array];
  _conditions = [NSMutableDictionary dictionary];
  _whenRead = [NSMutableArray array];
  _readers = dispatch_group_create();
  _view = [[SRView alloc] initWithFrame:(NSRect){ NSZeroPoint, screenSize }];
  _view.pointSize = screenSize;
  _view.wantsLayer = YES;
  _view.layer.backgroundColor = NSColor.blackColor.CGColor;
  __weak SRSession *weakSelf = self;
  _view.onInput = ^{
    [weakSelf used];
  };
  _window = [[SRMirrorWindow alloc] initWithScreenView:_view size:screenSize cornerRadius:cornerRadius];
  _window.delegate = self;
  [_window setName:title place:nil];
  _surfaceLayer = [CALayer layer];
  _surfaceLayer.frame = _view.bounds;
  _surfaceLayer.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
  _surfaceLayer.contentsGravity = kCAGravityResize;
  // No implicit animations: every frame swaps `contents`, which would otherwise cross-fade for 0.25 s.
  _surfaceLayer.actions = @{ @"contents": NSNull.null, @"contentsScale": NSNull.null, @"bounds": NSNull.null, @"position": NSNull.null };
  [_view.layer addSublayer:_surfaceLayer];
  [_window makeFirstResponder:_view];

  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &_port);
  mach_port_insert_right(mach_task_self(), _port, _port, MACH_MSG_TYPE_MAKE_SEND);
  _portSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, _port, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(_portSource, ^{
    [weakSelf drain];
  });
  mach_port_t port = _port;
  dispatch_source_set_cancel_handler(_portSource, ^{
    mach_port_destruct(mach_task_self(), port, -1, 0);
  });
  dispatch_resume(_portSource);
  return self;
}

// Where the last window of this app on this device was, at its scale. Else, or if another is there, to the right of the other app
// windows (this process's and any standalone viewers'), cascading from the left edge when the screen is full.
- (void)placeWindow {
  NSDictionary *place = _placeName ? [SRDefaults() dictionaryForKey:kPlaces][_placeName] : nil;
  NSPoint last = NSMakePoint([place[@"x"] doubleValue], [place[@"top"] doubleValue]);
  NSScreen *there = NSScreen.mainScreen;
  BOOL free = NO;
  for (NSScreen *screen in place ? NSScreen.screens : @[]) {
    if (NSPointInRect(NSMakePoint(last.x + 60, last.y - 20), screen.visibleFrame)) {
      there = screen;
      free = YES;
    }
  }
  for (SRMirrorWindow *w in NSApp.windows) {
    free &= !(w != _window && w.visible && [w isKindOfClass:SRMirrorWindow.class] && fabs(NSMinX(w.screenFrame) - last.x) < 10 && fabs(NSMaxY(w.screenFrame) - last.y) < 10);
  }
  _window.scale = MIN([place[@"scale"] doubleValue] ?: 1, [_window maxScaleIn:there.visibleFrame]);
  if (free) {
    [_window setScreenTopLeft:last];
    return;
  }
  NSArray *infos = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
  NSSet *owners = [NSSet setWithObjects:NSProcessInfo.processInfo.processName, @"viewer", nil];
  CGFloat maxX = 0, top = 0;
  int n = 0;
  for (NSDictionary *w in infos) {
    if (![owners containsObject:w[(id)kCGWindowOwnerName]] || [w[(id)kCGWindowLayer] intValue] != 0) {
      continue;
    }
    if ([w[(id)kCGWindowNumber] integerValue] == _window.windowNumber) {
      continue;
    }
    CGRect b;
    if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &b) || b.size.height < 100) {
      continue;
    }
    if (CGRectGetMaxX(b) > maxX) {
      maxX = CGRectGetMaxX(b);
      top = b.origin.y;
    }
    n++;
  }
  if (!n) {
    [_window center];
    return;
  }
  NSRect screen = NSScreen.mainScreen.visibleFrame, full = NSScreen.mainScreen.frame;
  NSPoint topLeft = NSMakePoint(maxX + 16, NSMaxY(full) - top);   // CG window bounds are top-left based
  if (topLeft.x + _window.frame.size.width > NSMaxX(screen)) {
    topLeft = NSMakePoint(NSMinX(screen) + 24 * n, NSMaxY(screen) - 24 * n);
  }
  [_window setFrameTopLeftPoint:topLeft];
}
- (void)rememberPlace {
  if (!_placeName) {
    return;
  }
  NSUserDefaults *defaults = SRDefaults();
  NSMutableDictionary *places = [[defaults dictionaryForKey:kPlaces] mutableCopy] ?: [NSMutableDictionary dictionary];
  NSRect screen = _window.screenFrame;
  places[_placeName] = @{ @"x": @(NSMinX(screen)), @"top": @(NSMaxY(screen)), @"scale": @(_window.scale) };
  [defaults setObject:places forKey:kPlaces];
}

- (BOOL)spawnArgv:(NSArray<NSString *> *)argv env:(NSArray<NSString *> *)env cwd:(NSString *)cwd
        bootstrap:(mach_port_t)bootstrap fds:(const int[3])fds from:(SRTemplate *)launchTemplate error:(NSString **)error {
  __weak SRSession *weakSelf = self;
  pid_t pid = [launchTemplate launchArgv:argv env:env cwd:cwd session:_port bootstrap:bootstrap fds:fds onExit:^(int status) {
    [weakSelf exited:status];
  }];
  if (!pid) {
    // The app's components find this session's port in mach_ports_lookup()[0].
    int r = SRSpawn(argv, env, cwd, _port, bootstrap, fds, _keptOpen, NO, &pid);
    if (r) {
      if (error) {
        *error = [NSString stringWithFormat:@"spawn %@: %s", argv.firstObject, strerror(r)];
      }
      return NO;
    }
    dispatch_source_t exit = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(exit, ^{
      dispatch_source_cancel(exit);
      int status = 0;
      waitpid(pid, &status, 0);
      [weakSelf exited:status];
    });
    dispatch_resume(exit);
  } else {
    _launchTemplate = launchTemplate;
  }
  _pid = pid;
  _takesScripts = [env indexOfObjectPassingTest:^BOOL(NSString *kv, NSUInteger i, BOOL *stop) {
    return [kv hasPrefix:@"SCRIPT_DISABLE="];
  }] == NSNotFound;
  _spawnTime = CFAbsoluteTimeGetCurrent();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLate * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [weakSelf becomeLate];
  });
  return YES;
}

- (void)dealloc {
  dispatch_source_cancel(_portSource);   // one that was never launched
}
- (void)exited:(int)st {
  if (_exited) {
    return;
  }
  _exited = YES;
  [self wake];
  dispatch_source_cancel(_portSource);
  if (_view.inputPort) {
    mach_port_deallocate(mach_task_self(), _view.inputPort);
  }
  _view.inputPort = MACH_PORT_NULL;
  self.marking = nil;
  [self noteControl];
  if (_scriptPort) {
    mach_port_deallocate(mach_task_self(), _scriptPort);
  }
  _scriptPort = MACH_PORT_NULL;
  NSArray *observers = [_layerObservers copy];
  SRLayerMirror *mirror = _mirror;
  [_layerObservers removeAllObjects];
  [self stopInspecting];
  for (void (^o)(SRLayerMirror *, NSDictionary *) in observers) {
    o(mirror, nil);
  }
  [_frameObservers removeAllObjects];
  if (_windowOpen && !_keepsWindow && (_terminated || !st)) {
    [self closeWindow];
  }
  _predecessor = nil;
  if (self.onExit) {
    self.onExit(self, st);
  }
  self.onExit = nil;   // they keep what keeps this session
  self.onReady = nil;
}

- (NSWindow *)window {
  return _window;
}
- (void)closeWindow {
  [self leaveWindow];
  if (_window.attachedSheet) {
    [_window endSheet:_window.attachedSheet];
  }
  [_window close];
}
- (BOOL)canOpenWindow {
  return !_drawsItself && (_ready || _late);
}
- (void)openWindow:(SROpening)how {
  if (!self.canOpenWindow) {
    _opening = MAX(_opening, how);
    return;
  }
  if ((_exited && !_windowOpen) || how == SROpeningNone || (_windowOpen && how == SROpeningBehind)) {
    return;
  }
  [self willOpenWindow];
  if (!_placed) {
    _placed = YES;
    [self placeWindow];
  }
  _brought |= how == SROpeningFront;
  SROpenWindow(_window, how == SROpeningFront);
  [self noteControl];
}
- (void)willOpenWindow {
  _windowOpen = YES;
  _window.frameHidden = [SRDefaults() boolForKey:SRFrameHidden];
  [self showControl];
  if (_surface) {   // a closed window's layer is left alone; catch up with the app
    _surfaceLayer.contents = (__bridge id)_surface;
  }
}
// The window of `old`, which has ended, becomes this one: in its place, for whoever was at it.
- (void)takePlaceOf:(SRSession *)old {
  SRMirrorWindow *before = old->_window;
  BOOL key = before.keyWindow, minimized = before.miniaturized;
  _tookOver = old->_tookOver;
  [self willOpenWindow];
  _placed = YES;
  _brought = old->_brought;
  _window.scale = before.scale;
  [_window setScreenTopLeft:NSMakePoint(NSMinX(before.screenFrame), NSMaxY(before.screenFrame))];
  if (minimized) {
    [_window miniaturize:nil];
  } else {
    [_window orderWindow:NSWindowAbove relativeTo:before.windowNumber];
  }
  SRInspector *inspector = old->_inspector;
  old->_inspector = nil;
  self.inspector = inspector;
  if (key) {
    [_window makeKeyWindow];
  }
  [self noteControl];
  [old closeWindow];
}

- (void)becomeLate {
  if (_ready || _exited) {
    return;
  }
  _late = YES;
  [self showState:self.whileStarting ? self.whileStarting() : nil];
  [self openAsAsked];
}
- (void)becomeReady {
  if (_ready || _exited) {
    return;
  }
  _ready = YES;
  [self showState:nil];
  [self openAsAsked];
  if (self.onReady) {
    self.onReady(self);
  }
}
- (void)openAsAsked {
  if (_predecessor.windowOpen) {
    [self takePlaceOf:_predecessor];
  }
  _predecessor = nil;
  [self openWindow:_opening];
  _opening = SROpeningNone;
}

- (void)showState:(SRStateView *)view {
  [_stateView removeFromSuperview];
  _stateView = view;
  _surfaceLayer.opacity = view ? 0.35 : 1;
  if (view) {
    [_view addSubview:view];
    SRAnnounce(_window, view.summary);
  }
}

- (void)terminateUntold {
  if (_pid > 0 && !_exited) {
    _terminated = YES;
    [self kill];
  }
}
// What a SIGKILL doesn't end is over for SkyRoom all the same, so that the app can run again.
- (void)kill {
  pid_t pid = _pid;
  kill(pid, SIGKILL);
  [self wake];
  __weak SRSession *weakSelf = self;
  void (^leaveAfter)(NSTimeInterval, BOOL) = ^(NSTimeInterval seconds, BOOL onlyHeld) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      SRSession *s = weakSelf;
      BOOL there = Process(pid).pbi_pid;
      if (!s || s->_exited || (onlyHeld && there && !IsHeld(pid))) {
        return;
      }
      s->_leftBecause = there ? WhyLeft(pid) : nil;
      [s->_launchTemplate forget:pid];
      [s exited:SIGKILL];
    });
  };
  leaveAfter(kKilled, YES);
  leaveAfter(kStuck, NO);
}
- (void)terminate {
  if (_pid <= 0 || _exited) {
    return;
  }
  if (self.suspended || IsHeld(_pid)) {   // as on iOS; one that is held can't answer
    [self terminateUntold];
    return;
  }
  _terminated = YES;
  mach_msg_header_t h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof h, .msgh_remote_port = _scriptPort,
                          .msgh_id = SR_MSG_APP_TERMINATE };
  BOOL told = (_sawFrame || _drawsItself) && _scriptPort && mach_msg(&h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof h, 0, MACH_PORT_NULL, 100, MACH_PORT_NULL) == KERN_SUCCESS;
  if (!told) {
    kill(_pid, SIGTERM);
  }
  pid_t pid = _pid;
  __weak SRSession *weakSelf = self;
  void (^killAfter)(double, BOOL) = ^(double seconds, BOOL onlyHung) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      SRSession *s = weakSelf;
      if (s && !s->_exited && s->_pid == pid && !(onlyHung && s->_ending)) {
        s->_hung |= onlyHung;
        [s kill];
      }
    });
  };
  if (told) {
    killAfter(2, YES);
  }
  killAfter(told ? 5 : 1.5, NO);
}

// ---- suspension (protocol.h SR_MSG_APP_STATE, docs/system.md)
- (BOOL)runsScript {
  for (SRScriptRun *run in _scripts) {
    if (run.running) {
      return YES;
    }
  }
  return NO;
}
static void AddWithStarted(pid_t pid, NSMutableArray<NSNumber *> *all) {
  [all addObject:@(pid)];
  pid_t started[256];
  int count = proc_listchildpids(pid, started, sizeof started);
  for (int i = 0; i < count && i < (int)(sizeof started / sizeof *started); i++) {
    AddWithStarted(started[i], all);
  }
}
- (NSArray<NSNumber *> *)processes {
  NSMutableArray<NSNumber *> *all = [NSMutableArray array];
  AddWithStarted(_pid, all);
  for (NSNumber *helper in _helpers) {
    AddWithStarted(helper.intValue, all);
  }
  return all;
}
static BOOL IsExtension(pid_t pid) {
  char path[PROC_PIDPATHINFO_MAXSIZE];
  return proc_pidpath(pid, path, sizeof path) > 0 && strstr(path, ".appex/");
}
- (void)suspend {
  NSMutableArray<NSNumber *> *stopped = [NSMutableArray array];
  for (NSNumber *pid in self.processes) {
    if ((pid.intValue == _pid || IsExtension(pid.intValue)) && !kill(pid.intValue, SIGSTOP)) {
      [stopped addObject:pid];
    }
  }
  _stopped = stopped;
}
- (void)wake {   // also as it ends: its extensions see that only if they run
  for (NSNumber *pid in _stopped.reverseObjectEnumerator) {
    kill(pid.intValue, SIGCONT);
  }
  _stopped = nil;
}
- (BOOL)isSuspended {
  return _stopped != nil;
}
- (void)appWants:(uint32_t)what {
  if (what == SR_APP_ENDING) {
    _ending = YES;
  } else if (what == SR_APP_EXPIRED) {
    _expired = YES;
    [self kill];
  } else if (what == SR_APP_SUSPEND && !_terminated && !self.runsScript) {
    [self suspend];
  }
}
- (void)leaveWindow {   // before its sheets go: that nobody is there any more is no answer to them
  if (!_windowOpen) {
    return;
  }
  _lastWatched = self.lastWatched;
  self.inspector = nil;
  self.marking = nil;
  [self rememberPlace];
  _windowOpen = _brought = _tookOver = NO;
  [self noteControl];
}
- (void)windowWillClose:(NSNotification *)n {
  [self leaveWindow];
  if (self.onWindowClose) {
    self.onWindowClose();
  }
}
- (void)windowDidBecomeKey:(NSNotification *)n {
  _brought = YES;
}

// ---- a person at it
- (void)used {
  _lastInput = [NSDate date];
}
- (BOOL)inControl {
  return _personal || _tookOver;
}
- (BOOL)attended {
  return _windowOpen && !_exited && self.inControl;
}
- (void)takeOver:(id)sender {
  _tookOver = _windowOpen && !_exited;
  [self noteControl];
}
- (void)giveBack:(id)sender {
  _tookOver = NO;
  [self noteControl];
}
- (void)showControl {
  SRControl control = _personal || _exited ? SRControlPlain : _tookOver ? SRControlTaken : SRControlLooking;
  if (_windowOpen && control != _window.control && control != SRControlPlain) {
    SRAnnounce(_window, _tookOver ? @"You’re in control" : @"Looking");
  }
  _window.control = control;
  _view.takesInput = self.attended && !_marking;
}
- (void)noteControl {   // once its window is there: a file panel comes up in it
  [self showControl];
  if (self.attended != _attended) {
    _attended = self.attended;
    [NSNotificationCenter.defaultCenter postNotificationName:SRSessionControlDidChangeNotification object:self];
  }
}
- (void)showOver:(NSView *)view {
  view.frame = _view.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  NSView *over = view == _marking ? _stateView : _marking ?: _stateView;
  [_view addSubview:view positioned:over ? NSWindowBelow : NSWindowAbove relativeTo:over];
}
- (void)setMarking:(NSView *)view {
  BOOL had = _marking != nil;
  [_marking removeFromSuperview];
  _marking = view;
  [self showControl];
  if (view) {
    [self showOver:view];
    [_window makeKeyWindow];   // the inspector may be, and Esc goes to the key one
  }
  if (view || had) {
    [_window makeFirstResponder:view ?: _view];
  }
}
- (void)mark:(id)sender {
  if (self.onMark) {
    self.onMark();
  }
}
- (void)setInspector:(SRInspector *)inspector {
  if (!inspector) {
    [_inspector detach];
  }
  _inspector = inspector;
  [inspector attachTo:_window];
  _window.inspected = inspector != nil;
}
- (void)conditions:(id)sender {
  if (self.onInspector) {
    self.onInspector(YES);
  }
}
- (void)inspector:(id)sender {
  if (self.onInspector) {
    self.onInspector(NO);
  }
}
- (void)say:(NSString *)text {
  [_window say:text];
}
- (void)setFrameName:(NSString *)name place:(NSString *)place {
  [_window setName:name place:place];
}
- (NSMenu *)frameMenu {
  return self.menuForFrame ? self.menuForFrame() : nil;
}

- (void)screenshot:(id)sender {
  if (NSEvent.modifierFlags & NSEventModifierFlagOption) {
    [self saveScreenshot];
  } else {
    [self copyScreenshot];
  }
}
- (BOOL)watched {
  return !_exited && ((_windowOpen && _brought) || _frameObservers.count || _layerObservers.count);
}
- (NSDate *)lastWatched {
  return self.watched ? [NSDate date] : _lastWatched;
}
- (NSSize)windowWillResize:(NSWindow *)w toSize:(NSSize)size {
  return [_window constrainFrameSize:size];
}
- (NSRect)windowWillUseStandardFrame:(NSWindow *)w defaultFrame:(NSRect)frame {
  return [_window standardFrameIn:frame];
}

- (BOOL)showsFrames {
  return _windowOpen || _frameObservers.count;
}

// Frame ownership (protocol.h): once this frame has been on screen for two refresh intervals — WindowServer
// composites a committed layer change at the next refresh — every older display buffer is off screen; tell the
// sim side so it can reuse them. Without a window that is at once. Frame observers may still be reading one of them: then
// it waits for them too.
- (void)acknowledgeFrame:(uint32_t)seq replyPort:(mach_port_t)reply bits:(mach_msg_bits_t)bits {
  if (!reply || MACH_MSGH_BITS_REMOTE(bits) != MACH_MSG_TYPE_PORT_SEND_ONCE) {
    return;
  }
  double refresh = !_windowOpen ? 0 : 1.0 / (_window.screen.maximumFramesPerSecond ?: 60);
  dispatch_group_t readers = _readers;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * refresh * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    dispatch_group_notify(readers, dispatch_get_main_queue(), ^{
      sr_frame_ack_msg_t a = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0), .msgh_size = sizeof a,
                                      .msgh_remote_port = reply, .msgh_id = SR_MSG_FRAME_ACK }, .on_screen_seq = seq,
                               .watched = self.showsFrames };
      if (mach_msg(&a.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof a, 0, 0, 0, 0) != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), reply);
      }
    });
  });
}

// ---------------------------------------------------------------- other viewers (session.h)
- (NSSize)screenSize {
  return _contentSize;
}
- (CGFloat)screenScale {
  return _contentScale;
}
- (void)notifyFrameObserver:(void (^)(IOSurfaceRef, CGSize, dispatch_block_t))observer {
  IOSurfaceRef s = (IOSurfaceRef)CFRetain(_surface);
  CGFloat sc = _contentScale ?: 1;   // the presented content can be smaller than the display buffer
  CGSize px = CGSizeMake(MIN(IOSurfaceGetWidth(s), (size_t)lround(_contentSize.width * sc) ?: IOSurfaceGetWidth(s)),
                         MIN(IOSurfaceGetHeight(s), (size_t)lround(_contentSize.height * sc) ?: IOSurfaceGetHeight(s)));
  dispatch_group_t readers = _readers;
  dispatch_group_enter(readers);
  __block BOOL called = NO;
  observer(s, px, ^{
    if (called) {
      return;
    }
    called = YES;
    CFRelease(s);
    dispatch_group_leave(readers);
  });
}
- (id)addFrameObserver:(void (^)(IOSurfaceRef, CGSize, dispatch_block_t))observer {
  id token = [observer copy];
  [_frameObservers addObject:token];
  if (_scriptPort && !_exited) {
    mach_msg_header_t h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof h, .msgh_remote_port = _scriptPort,
                            .msgh_id = SR_MSG_WATCHED };
    mach_msg(&h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof h, 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL);
  }
  if (_sawFrame && _surface && !_exited) {   // the newest frame: its buffer stays as it is until a newer one is acknowledged
    dispatch_async(dispatch_get_main_queue(), ^{
      if ([self->_frameObservers indexOfObjectIdenticalTo:token] != NSNotFound && self->_surface) {
        [self notifyFrameObserver:token];
      }
    });
  }
  return token;
}
- (void)removeFrameObserver:(id)token {
  if (token) {
    _lastWatched = self.lastWatched;
    [_frameObservers removeObjectIdenticalTo:token];
  }
}
- (void)forgetUnusedSurfacesLater {
  if (_forgetting) {
    return;
  }
  _forgetting = YES;
  __weak SRSession *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [weakSelf forgetUnusedSurfaces];
  });
}
- (void)forgetUnusedSurfaces {
  [_usedSurfaces addObject:@(IOSurfaceGetID(_surface))];
  for (NSNumber *key in _surfaces.allKeys) {
    if (![_usedSurfaces containsObject:key]) {
      [_surfaces removeObjectForKey:key];
    }
  }
  [_usedSurfaces removeAllObjects];
  _forgetting = NO;
  if (_surfaces.count > 1) {
    [self forgetUnusedSurfacesLater];
  }
}

// SIMFB_CHECK=1 (diagnostic): the sim side sends each frame's checksum at present time. Just before the window moves
// on to the next frame, re-checksum the surface it has been showing: a difference means the producer drew into that
// buffer while it was still on screen (tearing/flicker).
- (void)checkDisplayedFrame:(const sr_frame_msg_t *)f {
  static int on = -1;
  if (on < 0) {
    on = getenv("SIMFB_CHECK") != NULL;
  }
  if (!on || f->h.msgh_size < sizeof *f || !f->checksum) {
    return;
  }
  static mach_timebase_info_data_t tb;
  if (!tb.denom) {
    mach_timebase_info(&tb);
  }
  static uint64_t frames, overwritten;
  if (_shownChecksum && _surfaces[@(_shownSurfaceID)]) {
    IOSurfaceRef shown = (__bridge IOSurfaceRef)_surfaces[@(_shownSurfaceID)];
    uint32_t now = sr_surface_checksum(shown);
    double onScreenMs = (mach_absolute_time() - _shownSince) * tb.numer / tb.denom / 1e6;
    frames++;
    if (now != _shownChecksum) {
      overwritten++;
      fprintf(stderr, "[frame-check] surface %u changed while on screen (shown %.1f ms, next frame is surface %u)\n",
              _shownSurfaceID, onScreenMs, f->surface_id);
    }
    if (frames % 60 == 0) {
      fprintf(stderr, "[frame-check] %llu frames, %llu overwritten while on screen\n", frames, overwritten);
    }
  }
  _shownSurfaceID = f->surface_id;
  _shownChecksum = f->checksum;
  _shownSince = mach_absolute_time();
}

// ---------------------------------------------------------------- what the app runs under (protocol.h SR_MSG_CONDITIONS)
- (void)readConditions:(dispatch_block_t)done {
  _asked = YES;
  [self askForConditions];
  if (!done) {
    return;
  }
  if (!_scriptPort || self.suspended || _exited) {
    done();
    return;
  }
  __block BOOL called = NO;
  dispatch_block_t once = ^{
    if (!called) {
      called = YES;
      done();
    }
  };
  [_whenRead addObject:once];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), once);
}
- (void)askForConditions {
  mach_msg_header_t h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof h, .msgh_remote_port = _scriptPort,
                          .msgh_id = SR_MSG_CONDITIONS };
  if (_asked && _scriptPort) {
    mach_msg(&h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof h, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
  }
}
- (void)appTold:(NSDictionary *)told {
  NSDictionary *before = [_conditions copy];
  [_conditions addEntriesFromDictionary:told];
  [_conditions removeObjectForKey:@"location"];
  if (told[@"privacy"]) {
    NSArray<dispatch_block_t> *waiting = _whenRead;
    _whenRead = [NSMutableArray array];
    for (dispatch_block_t done in waiting) {
      done();
    }
  }
  if (told[@"location"] || ![before isEqual:_conditions]) {
    [NSNotificationCenter.defaultCenter postNotificationName:SRSessionConditionsDidChangeNotification object:self userInfo:told];
  }
}
- (void)shareLocationRights:(NSDictionary<NSString *, NSString *> *)rights {
  if (_conditions[@"privacy"]) {
    NSMutableDictionary *all = [_conditions[@"privacy"] mutableCopy];
    all[@"location"] = rights[@"location"];
    all[@"location-always"] = rights[@"location-always"];
    [self appTold:@{ @"privacy": all }];
  }
}

// ---------------------------------------------------------------- scripts (scriptrun.h)
- (SRScriptRun *)runScript:(NSString *)source flags:(uint32_t)flags output:(void (^)(NSString *key, NSString *text))output {
  if (_exited || !_scriptPort) {
    return nil;
  }
  [self wake];
  SRScriptRun *run = [[SRScriptRun alloc] initWithSource:source flags:flags scriptPort:_scriptPort output:output];
  [_scripts addObject:run];
  return run;
}
- (BOOL)isUsable {
  return (_sawFrame || _drawsItself) && !_exited && (_scriptPort || !_takesScripts);
}
- (void)whenUsable:(dispatch_block_t)block {
  _whenUsable = _whenUsable ?: [NSMutableArray array];
  [_whenUsable addObject:[block copy]];
  [self noteUsable];
}
- (void)noteUsable {
  if (!self.usable) {
    return;
  }
  NSArray *blocks = _whenUsable;
  _whenUsable = nil;
  for (dispatch_block_t b in blocks) {
    b();
  }
}

// SR_MSG_HELPER
- (void)startHelper:(sr_template_launch_msg_t)m {
  NSMutableArray<NSString *> *strings = [NSMutableArray array];
  const char *start = m.strings.address, *end = start + m.strings.size;
  for (const char *s = start; s < end; s += strlen(s) + 1) {
    [strings addObject:@(s) ?: @""];
  }
  vm_deallocate(mach_task_self(), (vm_address_t)start, m.strings.size);
  NSMutableSet<NSNumber *> *helpers = _helpers;
  void (^launch)(SRTemplate *) = ^(SRTemplate *t) {
    int fds[3];
    for (int i = 0; i < 3; i++) {
      fds[i] = fileport_makefd(m.fds[i].name);
      mach_port_deallocate(mach_task_self(), m.fds[i].name);
    }
    NSArray *argv = [strings subarrayWithRange:NSMakeRange(0, m.argc)], *env = [strings subarrayWithRange:NSMakeRange(m.argc, m.envc)];
    sr_template_app_msg_t answer = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0), .msgh_size = sizeof answer,
                                            .msgh_remote_port = m.h.msgh_remote_port, .msgh_id = SR_MSG_TEMPLATE_LAUNCHED } };
    __block pid_t pid = [t launchArgv:argv env:env cwd:strings.lastObject session:self->_port bootstrap:m.bootstrap.name fds:fds onExit:^(int status) {
      [helpers removeObject:@(pid)];
    }];
    if (pid) {
      [helpers addObject:@(pid)];
    }
    answer.pid = pid;
    mach_msg(&answer.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof answer, 0, 0, 100, 0);
    mach_port_deallocate(mach_task_self(), m.bootstrap.name);
    for (int i = 0; i < 3; i++) {
      close(fds[i]);
    }
  };
  if (self.templateForHelper) {
    self.templateForHelper([strings subarrayWithRange:NSMakeRange(0, m.argc)], [strings subarrayWithRange:NSMakeRange(m.argc, m.envc)], launch);
  } else {
    launch(nil);
  }
}

static NSDictionary *Told(sr_script_msg_t *m) {
  NSData *data = [NSData dataWithBytes:m->data.address length:m->data.size];
  vm_deallocate(mach_task_self(), (vm_address_t)m->data.address, m->data.size);
  NSDictionary *told = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
  return [told isKindOfClass:NSDictionary.class] ? told : nil;
}
// SR_MSG_PICK
- (void)appPicks:(NSDictionary *)asked reply:(mach_port_t)reply {
  if (!self.choose) {
    return;
  }
  if (!MACH_PORT_VALID(reply)) {
    self.choose(nil, nil);
    return;
  }
  self.choose(asked, ^(NSDictionary *chosen) {
    NSData *d = [NSPropertyListSerialization dataWithPropertyList:chosen format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    sr_script_msg_t m = sr_script_msg(SR_MSG_PICK, reply, MACH_MSG_TYPE_MOVE_SEND_ONCE, d.bytes, d.length);
    if (mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL) != KERN_SUCCESS) {
      mach_msg_destroy(&m.h);
    }
  });
}

- (void)drain {
  union {
    sr_template_launch_msg_t helper;
    mach_msg_header_t h;
    sr_port_msg_t p;
    sr_frame_msg_t f;
    sr_text_state_msg_t t;
    sr_app_state_msg_t a;
    sr_script_msg_t s;
    char buf[1024];
  } m;
  while (!_exited && mach_msg(&m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof m, _port, 0, 0) == KERN_SUCCESS) {
    switch (m.h.msgh_id) {
      case SR_MSG_HELLO:
        if (_view.inputPort) {
          mach_port_deallocate(mach_task_self(), _view.inputPort);
        }
        _view.inputPort = m.p.port.name;
        break;
      case SR_MSG_TEXT_STATE:
        if (m.h.msgh_size >= sizeof(sr_text_state_msg_t)) {
          [_view textInputFocused:m.t.focused != 0 caret:NSMakeRect(m.t.x, m.t.y, m.t.width, m.t.height)];
        }
        break;
      case SR_MSG_HELPER:
        [self startHelper:m.helper];
        break;
      case SR_MSG_APP_STATE:
        [self appWants:m.a.state];
        break;
      case SR_MSG_CONDITIONS: {
        NSDictionary *told = Told(&m.s);
        if (told) {
          [self appTold:told];
        }
        break;
      }
      case SR_MSG_PICK:
        [self appPicks:Told(&m.s) reply:m.h.msgh_remote_port];
        break;
      case SR_MSG_SCRIPT_HELLO:
        if (_scriptPort) {
          mach_port_deallocate(mach_task_self(), _scriptPort);
        }
        _scriptPort = m.p.port.name;
        if (_drawsItself) {
          [self becomeReady];
        } else {
          [self askForConditions];   // one that has started itself again has forgotten
        }
        [self noteUsable];
        break;
      case SR_MSG_SURFACE: {
        // CA rotates between up to 3 framebuffers, so this arrives on most frames: cache surfaces by id.
        IOSurfaceRef s = IOSurfaceLookupFromMachPort(m.p.port.name);
        mach_port_deallocate(mach_task_self(), m.p.port.name);
        if (!s) {
          break;
        }
        NSNumber *key = @(IOSurfaceGetID(s));
        id cached = _surfaces[key];
        if (cached) {
          CFRelease(s);
        } else {
          _surfaces[key] = (__bridge_transfer id)s;
          cached = _surfaces[key];
          [self forgetUnusedSurfacesLater];
        }
        _surface = (__bridge IOSurfaceRef)cached;
        CGFloat sc = m.p.scale > 0 ? m.p.scale : 3;
        NSSize content = NSMakeSize(m.p.w / sc, m.p.h_px / sc);
        if (!NSEqualSizes(content, _contentSize) || sc != _contentScale) {
          _contentSize = content;
          _contentScale = sc;
          _view.pointSize = content;
          _window.screenSize = content;   // keeps the screen's top-left
          _surfaceLayer.contentsScale = sc;
        }
        break;
      }
      case SR_MSG_FRAME:
        _drawnAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        [self checkDisplayedFrame:&m.f];
        if (!_sawFrame) {
          _sawFrame = YES;
          // let CA commit this frame's contents before the window appears, so it never shows black
          dispatch_async(dispatch_get_main_queue(), ^{
            [self becomeReady];
            [self noteUsable];
          });
          fprintf(stderr, "[skyroomd] %s (pid %d) first frame %.3f s after spawn (t=%.3f)\n", _title.UTF8String, _pid,
                  CFAbsoluteTimeGetCurrent() - _spawnTime, CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970);
        }
        {
          // show exactly the display buffer this frame was copied into (protocol.h: frame ownership)
          id named = m.h.msgh_size >= sizeof(sr_frame_msg_t) ? _surfaces[@(m.f.surface_id)] : nil;
          if (named) {
            _surface = (__bridge IOSurfaceRef)named;
            [_usedSurfaces addObject:@(m.f.surface_id)];
            _frameTime = CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits(m.f.present_time));
          }
          // Re-setting the same IOSurface makes CA pick up the new pixels (actions are disabled on this layer).
          if (_windowOpen) {
            _surfaceLayer.contents = nil;
            _surfaceLayer.contents = (__bridge id)_surface;
          }
          for (id o in [_frameObservers copy]) {
            [self notifyFrameObserver:o];
          }
          [self acknowledgeFrame:m.f.seq replyPort:m.h.msgh_remote_port bits:m.h.msgh_bits];
        }
        break;
      default:
        mach_msg_destroy(&m.h);
    }
  }
}
@end
