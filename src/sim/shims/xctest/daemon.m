// daemon.m — testmanagerd's end of the test session, as the NSXPCConnection XCTRunnerDaemonSession talks to it through.
// For UI tests it does what testmanagerd does for the runner: launches the app and follows its state (through SkyRoom's
// socket, as the skyroom command does), asks its accessibility server for snapshots and attributes, and has target.m in
// the app play touches and keys.
#import "xctest.h"
#import "spi.h"
#import "peer.h"
#import "clock.h"
#import "skyroomd_proto.h"
#import <CoreLocation/CoreLocation.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <fcntl.h>

// XCUIApplicationState
enum { SRNotRunning = 1, SRBackground = 3, SRForeground = 4 };

static NSError *Error(NSString *message) {
  return [NSError errorWithDomain:@"SkyRoom" code:1 userInfo:@{ NSLocalizedDescriptionKey: message }];
}
@class SRConnection;
static SRConnection *Connection(void);

// ---------------------------------------------------------------- the apps under test
@interface SRTarget : NSObject
@property(copy) NSString *bundleID, *path;
@property int pid;
@property NSUInteger state;
@property SRPeer *peer;
@property id found;   // by the last query: XCTest keeps an element without the tree it is in, and then asks for its app
@property(copy) NSString *noWindow;   // that a macOS app had none open at the last query
@property int springBoard;   // the process ID of its own, 0: it has none
@property(copy) NSArray<NSString *> *forgotten;   // the permissions it asks for anew when it is launched
@property int server;   // the connection to SkyRoom that keeps it running
@end
@implementation SRTarget
@end

static NSMutableDictionary<NSString *, SRTarget *> *Targets(void) {
  static NSMutableDictionary *targets;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    targets = [NSMutableDictionary dictionary];
  });
  return targets;
}
static SRTarget *TargetFor(NSString *bundleID, NSString *path) {
  @synchronized(Targets()) {
    SRTarget *t = Targets()[bundleID];
    if (!t) {
      t = [SRTarget new];
      t.bundleID = bundleID;
      t.state = SRNotRunning;
      Targets()[bundleID] = t;
    }
    t.path = path ?: t.path;
    return t;
  }
}
// The SpringBoard of the app last in front (docs/springboard.md). It runs for the tests all the time: as process 1 until
// the app has started it, which it does when it needs it or when a test looks into it.
static SRTarget *SpringBoard(void) {
  return TargetFor(@"com.apple.springboard", @"/System/Library/CoreServices/SpringBoard.app");
}
// The app of the test run that opens `url`.
static SRTarget *TargetForURL(NSURL *url) {
  NSDictionary *plan = SRTestPlan();
  for (NSString *path in [@[ plan[@"app"] ] arrayByAddingObjectsFromArray:plan[@"products"] ?: @[]]) {
    NSBundle *app = [NSBundle bundleWithPath:path];
    for (NSDictionary *type in app.infoDictionary[@"CFBundleURLTypes"]) {
      for (NSString *scheme in type[@"CFBundleURLSchemes"]) {
        if ([scheme caseInsensitiveCompare:url.scheme ?: @""] == NSOrderedSame) {
          return TargetFor(app.bundleIdentifier, path);
        }
      }
    }
  }
  return nil;
}
static SRTarget *TargetWithPID(int pid) {
  if (pid == 1) {   // XCTest may still ask for it as that when the app has just started it
    return SpringBoard();
  }
  @synchronized(Targets()) {
    for (SRTarget *t in Targets().allValues) {
      if (t.pid == pid && t.state != SRNotRunning) {
        return t;
      }
    }
    return nil;
  }
}
static SRTarget *Foreground(void) {
  @synchronized(Targets()) {
    for (SRTarget *t in Targets().allValues) {
      if (t.state == SRForeground && t != SpringBoard()) {
        return t;
      }
    }
    return nil;
  }
}

NSString *SRNoWindow(void) {
  return Foreground().noWindow;
}

static void Report(SRTarget *t) {
  static NSUInteger event;
  id snapshot = [[NSClassFromString(@"XCTApplicationStateSnapshot") alloc] initWithBundleID:t.bundleID path:t.path runState:t.state
                                                                                  processID:t.state == SRNotRunning ? 0 : t.pid
                                                                           activationPolicy:0 eventID:++event
                                                                                processName:t.path.lastPathComponent.stringByDeletingPathExtension];
  [[(id)Connection() exportedObject] _XCT_applicationDidUpdateState:snapshot];
  if (t.state != SRNotRunning && !TARGET_OS_OSX) {   // kAXPidStatusChangedNotification: accessibility answers
    NSDictionary *status = @{ @"pid": @(t.pid), @"suspended": @(t.state != SRForeground) };
    [[(id)Connection() exportedObject] _XCT_receivedAccessibilityNotification:1021 fromElement:nil
                                                                      payload:[NSKeyedArchiver archivedDataWithRootObject:status requiringSecureCoding:YES error:nil]];
  }
}

// The app shows an alert: only now XCTest looks for one in it, before a touch (addUIInterruptionMonitor).
static void ReportAlert(SRTarget *t) {
  id element = [NSClassFromString(@"XCAccessibilityElement") elementWithProcessIdentifier:t.pid];
  [[(id)Connection() exportedObject] _XCT_receivedAccessibilityNotification:1006 fromElement:element payload:nil];   // kAXAlertNotification
}
static SRTarget *gLast;        // the app last in front
static BOOL gHome;             // a test has looked into SpringBoard, and so sees the Home Screen
static BOOL gAlert;            // one of iOS was up when SpringBoard was asked last
static double gHingeAngle;     // of an iPhone Duo, in radians
static void Background(SRTarget *t, void (^done)(NSError *)) {
  t.state = SRBackground;
  [t.peer send:@{ @"op": @"system", @"name": @"background", @"args": @{ @"home": @(gHome && t == gLast) } } reply:^(NSDictionary *answer) {
    done(answer[@"error"]);
  }];
}
// The app whose display the screen shows: its own content, or its SpringBoard's Home Screen.
static SRTarget *OnScreen(void) {
  return Foreground() ?: gLast.springBoard ? gLast : nil;
}
static void ReportSpringBoard(int pid) {
  if (TARGET_OS_OSX) {
    return;
  }
  SpringBoard().pid = pid > 0 ? pid : 1;
  SpringBoard().state = SRForeground;
  SpringBoard().peer = gLast.peer;
  Report(SpringBoard());
}
// `t` is on screen now, so the app that was is in the background.
static void CameForward(SRTarget *t) {
  if (t.state == SRForeground) {
    return;
  }
  SRTarget *before = Foreground();
  gLast = t;
  t.state = SRForeground;
  Report(t);
  ReportSpringBoard(t.springBoard);
  if (before) {
    Background(before, ^(NSError *error) {});
  }
}
// What the app tells the runner by itself.
static void Heard(SRTarget *t, NSDictionary *message) {
  if (message[@"alert"]) {
    ReportAlert(t);
  } else if (message[@"springboard"]) {
    t.springBoard = [message[@"springboard"] intValue];
    if (t == gLast && t.springBoard != SpringBoard().pid) {
      ReportSpringBoard(t.springBoard);
    }
  } else if ([message[@"foreground"] boolValue]) {
    CameForward(t);
  } else if (t.state != SRNotRunning) {
    t.state = SRBackground;
    Report(t);
  }
}
// `use` once SpringBoard is there and has shown what the app asked it for. Starts it if `wanted`.
static void WithSpringBoard(BOOL wanted, void (^use)(NSError *)) {
  gAlert = NO;
  if (!wanted && !gLast.springBoard) {
    use(nil);
    return;
  }
  if (gLast.state == SRNotRunning || !gLast) {
    use(Error(@"SpringBoard runs beside the app under test, and none runs"));
    return;
  }
  if (gHingeAngle) {
    use(wanted ? Error(@"SpringBoard is there only while the iPhone Duo is closed: set XCUIDevice.shared.hinge.angle to 0 first") : nil);
    return;
  }
  BOOL home = wanted && !gHome && gLast.state == SRBackground;
  gHome = gHome || wanted;
  NSDictionary *ready = @{ @"op": @"system", @"name": @"springboard", @"args": @{ @"operation": @"ready" } };
  NSDictionary *background = @{ @"op": @"system", @"name": @"background", @"args": @{ @"home": @YES } };
  SRTarget *t = gLast;
  void (^whenReady)(NSDictionary *) = ^(NSDictionary *answer) {
    if (answer[@"value"]) {
      Heard(t, @{ @"springboard": answer[@"value"][@"pid"] });
      gAlert = [answer[@"value"][@"alert"] boolValue];
      if (gAlert) {
        ReportAlert(SpringBoard());
      }
    }
    use(answer[@"error"]);
  };
  [t.peer send:home ? background : ready reply:^(NSDictionary *answer) {
    if (home) {
      [t.peer send:ready reply:whenReady];
    } else {
      whenReady(answer);
    }
  }];
}

// ---------------------------------------------------------------- the device's settings
// What the tests set on the device (docs/fidelity.md). It has no hardware keyboard, so the on-screen one comes up.
static NSMutableDictionary<NSString *, NSString *> *DeviceSettings(void) {
  static NSMutableDictionary *settings;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    settings = TARGET_OS_OSX ? [NSMutableDictionary dictionary] : [@{ @"keyboard": @"software", @"springboard": @"on" } mutableCopy];
  });
  return settings;
}
static void Set(NSDictionary<NSString *, NSString *> *changes, void (^done)(NSError *)) {
  [DeviceSettings() addEntriesFromDictionary:changes];
  SRTarget *t = Foreground();
  if (!t) {
    done(nil);
    return;
  }
  [t.peer send:@{ @"op": @"set", @"settings": changes } reply:^(NSDictionary *answer) {
    done(answer[@"error"]);
  }];
}

static NSUInteger gHeld;   // the modifier keys in a macOS app, as XCUIKeyModifierFlags

// Launches the app through SkyRoom; `done` when it is on screen and answers, or couldn't be launched.
static void Launch(SRTarget *t, NSArray *arguments, NSDictionary *environment, NSURL *url, void (^done)(NSError *)) {
  NSDictionary *plan = SRTestPlan();
  NSMutableDictionary *request = [plan[@"launch"] mutableCopy];
  NSMutableDictionary *env = [NSMutableDictionary dictionaryWithDictionary:request[@"env"]];
  [env addEntriesFromDictionary:environment];
  env[@"SKYROOM_ACCESSIBILITY"] = @"1";
  env[@"SKYROOM_AUTOMATION_SUPPORT"] = plan[@"automationSupport"];
  env[@"SKYROOM_TEST_RUNNER"] = NSBundle.mainBundle.bundlePath;
  env[@"SKYROOM_PRIVACY_RESET"] = [t.forgotten componentsJoinedByString:@","];
  t.forgotten = nil;
  NSMutableArray *settings = [NSMutableArray array];
  for (NSString *k in DeviceSettings()) {
    [settings addObject:[NSString stringWithFormat:@"%@=%@", k, DeviceSettings()[k]]];
  }
  env[@"SKYROOM_SETTINGS"] = [settings componentsJoinedByString:@"\n"];
  NSMutableArray *list = [NSMutableArray array];
  for (NSString *k in env) {
    [list addObject:[NSString stringWithFormat:@"%@=%@", k, env[k]]];
  }
  request[@"action"] = @"run";
  request[@"env"] = list;
  request[@"argv"] = [@[ t.path ] arrayByAddingObjectsFromArray:arguments ?: @[]];
  request[@"cwd"] = @"/";
  request[@"launch"] = url ? @{ @"name": @"openurl", @"args": @{ @"url": url.absoluteString } } : nil;

  struct sockaddr_un address;
  int server = socket(AF_UNIX, SOCK_STREAM, 0), pair[2];
  if (skyroomd_socket_addr([plan[@"server"] fileSystemRepresentation], &address) || connect(server, (struct sockaddr *)&address, sizeof address) ||
      socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) {
    done(Error(@"can't reach SkyRoom"));
    return;
  }
  fcntl(server, F_SETFD, FD_CLOEXEC);
  fcntl(pair[0], F_SETFD, FD_CLOEXEC);
  int fds[3] = { pair[1], 1, 2 };
  skyroomd_send(server, (__bridge CFDictionaryRef)request, fds, 3);
  t.server = server;
  int appEnd = pair[1];   // open until the app has it: macOS shuts down a socket whose only reference is a message
  dispatch_block_t release = SRHoldClock("a launch", 60);
  __block void (^finish)(NSError *) = done;
  void (^once)(NSError *) = ^(NSError *error) {
    void (^f)(NSError *);
    @synchronized(t) {
      f = finish;
      finish = nil;
    }
    if (f) {
      close(appEnd);
      f(error);
      release();
    }
  };
  t.peer = [[SRPeer alloc] initWithSocket:pair[0] handler:^(NSDictionary *message, SRReply reply) {
    Heard(t, message);
    if ([message[@"op"] isEqual:@"ready"] && gHeld) {
      [t.peer send:@{ @"op": @"play", @"events": @[ @{ @"kind": @"hold", @"modifiers": @(gHeld) } ] } reply:^(NSDictionary *answer) {
        once(answer[@"error"]);
      }];
    } else if ([message[@"op"] isEqual:@"ready"]) {
      once(nil);
    }
    reply(nil);
  } closed:^{}];
  [NSThread detachNewThreadWithBlock:^{
    NSString *failure = @"the app quit as it launched";
    for (NSDictionary *m; (m = CFBridgingRelease(skyroomd_recv(server, NULL, NULL)));) {
      if (m[@"pid"]) {
        t.pid = [m[@"pid"] intValue];
        continue;
      }
      failure = m[@"error"] ?: failure;
      break;
    }
    close(server);
    t.state = SRNotRunning;
    Report(t);
    Heard(t, @{ @"springboard": @0 });
    once(Error(failure));
  }];
}

// What SkyRoom answers a request like the skyroom command's.
static NSDictionary *AskSkyRoom(NSDictionary *request) {
  dispatch_block_t release = SRHoldClock("SkyRoom", 60);
  struct sockaddr_un address;
  int server = socket(AF_UNIX, SOCK_STREAM, 0);
  NSDictionary *answer;
  if (!skyroomd_socket_addr([SRTestPlan()[@"server"] fileSystemRepresentation], &address) && !connect(server, (struct sockaddr *)&address, sizeof address) &&
      !skyroomd_send(server, (__bridge CFDictionaryRef)request, NULL, 0)) {
    answer = CFBridgingRelease(skyroomd_recv(server, NULL, NULL));
  }
  close(server);
  release();
  return answer ?: @{ @"error": @"can't reach SkyRoom" };
}

static void Terminate(SRTarget *t, void (^done)(NSError *)) {
  if (t.state == SRNotRunning) {
    done(nil);
    return;
  }
  if (t == SpringBoard()) {   // the one of iOS would start again, which puts the app in the background
    t.state = SRNotRunning;
    Report(t);
    SRTarget *app = Foreground();
    app ? Background(app, done) : done(nil);
    return;
  }
  dispatch_block_t release = SRHoldClock("the app's end", 60);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    AskSkyRoom(@{ @"action": @"quit", @"instance": @(t.pid).stringValue, @"untold": @YES });
    while (t.state != SRNotRunning) {
      usleep(5000);
    }
    done(nil);
    release();
  });
}

static void BringForward(SRTarget *t, void (^done)(NSError *)) {
  if (TARGET_OS_OSX) {   // a hidden app is always in front
    done(nil);
    return;
  }
  [t.peer send:@{ @"op": @"set", @"settings": DeviceSettings() } reply:^(NSDictionary *answer) {}];
  [t.peer send:@{ @"op": @"system", @"name": @"foreground" } reply:^(NSDictionary *answer) {
    CameForward(t);
    done(answer[@"error"]);
  }];
}

// Launching an app that runs brings it back: XCUIApplication's launch() terminates it first, activate() doesn't.
void SRLaunchApp(NSString *bundleID, NSString *path, NSArray *arguments, NSDictionary *environment, NSURL *url, void (^done)(NSError *)) {
  SRTarget *t = TargetFor(bundleID, path.length ? path : nil);
  if (t == SpringBoard()) {
    WithSpringBoard(YES, ^(NSError *error) {
      if (!error && t.state == SRNotRunning) {
        ReportSpringBoard(gLast.springBoard);
      }
      done(error);
    });
  } else if (!t.path) {
    done(Error([NSString stringWithFormat:@"skyroom test doesn't know where the app %@ is", bundleID]));
  } else if (TARGET_OS_OSX && Foreground() && Foreground() != t) {
    done(Error([NSString stringWithFormat:@"skyroom test runs one macOS app at a time: terminate %@ before %@ is launched", Foreground().bundleID, bundleID]));
  } else if (t.state == SRNotRunning) {
    Launch(t, arguments, environment, url, done);
  } else {
    BringForward(t, done);
  }
}

void SRTerminateApp(NSString *bundleID, void (^done)(NSError *)) {
  Terminate(TargetFor(bundleID, nil), done);
}

// ---------------------------------------------------------------- events
// XCPointerEvent's eventType
enum { SRPressDown = 1, SRMove = 2, SRLiftUp = 3, SRDrag = 4, SRScroll = 5, SRSwipe = 6, SRModifiers = 8, SRKey = 9, SRText = 10 };

// The moves from one point to the next, one per frame of the screen, as testmanagerd makes them.
static void AddMoves(NSMutableArray *events, int finger, CGPoint from, double start, CGPoint to, double end) {
  int steps = MAX(1, (int)ceil((end - start) * 60));
  for (int i = 1; i <= steps; i++) {
    double part = (double)i / steps;
    [events addObject:@{ @"offset": @(start + (end - start) * part), @"finger": @(finger), @"phase": @(SRMove),
                         @"x": @(from.x + (to.x - from.x) * part), @"y": @(from.y + (to.y - from.y) * part) }];
  }
}

// What the event record says, as target.m plays it.
static NSArray *EventsOf(id record, NSError **error) {
  NSMutableArray *events = [NSMutableArray array];
  int finger = 0;
  for (id path in [record eventPaths]) {
    CGPoint at = CGPointZero;
    double offset = 0;
    for (id e in [path pointerEvents]) {
      switch ([e eventType]) {
        case SRPressDown:
        case SRLiftUp: {
          at = [e coordinate];
          [events addObject:@{ @"offset": @([e offset]), @"finger": @(finger), @"phase": @([e eventType]), @"x": @(at.x), @"y": @(at.y) }];
          break;
        }
        case SRMove:
          AddMoves(events, finger, at, offset, [e coordinate], [e offset]);
          at = [e coordinate];
          break;
        case SRModifiers:
          [events addObject:@{ @"offset": @([e offset]), @"modifiers": @([e keyModifierFlags]) }];
          break;
        case SRKey:
          [events addObject:@{ @"offset": @([e offset]), @"key": [e key], @"modifiers": @([e keyModifierFlags]) }];
          break;
        case SRText:
          [events addObject:@{ @"offset": @([e offset]), @"text": [e string] }];
          break;
        default:
          *error = SRRefusal([NSString stringWithFormat:@"skyroom test can't play the event %@", e]);
          return nil;
      }
      offset = [e offset];
    }
    finger++;
  }
  [events sortWithOptions:NSSortStable usingComparator:^(NSDictionary *a, NSDictionary *b) {
    return [a[@"offset"] compare:b[@"offset"]];
  }];
  if (getenv("XCTEST_VERBOSE")) {
    LOG("%s: %lu events, orientation %ld", [record description].UTF8String, (unsigned long)events.count, (long)[record interfaceOrientation]);
  }
  return events;
}

// What the event record says, as src/mac/xctest/target.m plays it. "for": how long until the next one, or until it has the whole duration.
static NSArray *MacEventsOf(id record, NSError **error) {
  enum { SRNone = 0, SRLeftButton = 1, SRRightButton = 2, SRKnownFlags = 0x1E };   // shift, control, option, command
  enum { SRBegan = 1, SRChanged = 2, SREnded = 4 };
  NSMutableArray<NSMutableDictionary *> *events = [NSMutableArray array];
  void (^add)(NSDictionary *) = ^(NSDictionary *event) {
    [events addObject:[event mutableCopy]];
  };
  NSMutableDictionary *held = nil;   // the last event while a button is down
  double since = 0;
  CGPoint at = CGPointZero;
  BOOL moved = NO;
  for (id e in [[record eventPaths].firstObject pointerEvents]) {
    NSUInteger type = [e eventType];
    BOOL button = type == SRPressDown || type == SRLiftUp, keys = type == SRKey || type == SRModifiers, scroll = type == SRScroll || type == SRSwipe;
    BOOL known = type == SRNone || type == SRText || scroll || (type == SRMove && !held) || (type == SRDrag && held) ||
                 (button && ([e buttonType] == SRLeftButton || [e buttonType] == SRRightButton)) || (keys && !([e keyModifierFlags] & ~SRKnownFlags));
    if (!known || [record eventPaths].count != 1) {
      *error = SRRefusal([NSString stringWithFormat:@"skyroom test can't play \"%@\" in a macOS app: %@", [record name], e]);
      return nil;
    }
    if (type == SRNone) {
      continue;
    }
    NSUInteger flags = [e keyModifierFlags] | (keys && [e mergeModifierFlagsWithCurrentFlags] ? gHeld : 0);
    double offset = [e offset], step = [e duration] / MAX(1, ceil([e duration] * 60));
    int steps = MAX(1, ceil([e duration] * 60));
    held[@"for"] = @(offset - since);
    if (scroll && moved) {
      add(@{ @"kind": @"hover", @"x": @(at.x), @"y": @(at.y) });
    }
    moved = type == SRMove || (moved && !scroll && type != SRPressDown);
    if (type == SRMove) {
      at = [e destination];
    } else if (type == SRPressDown) {
      at = [e coordinate];
      add(@{ @"kind": @"press", @"x": @(at.x), @"y": @(at.y), @"right": @([e buttonType] == SRRightButton), @"clicks": @([e clickCount]) });
      held = events.lastObject;
      since = offset;
    } else if (type == SRDrag) {
      CGPoint to = [e destination];
      for (int i = 1; i <= steps; i++) {
        add(@{ @"kind": @"drag", @"x": @(at.x + (to.x - at.x) * i / steps), @"y": @(at.y + (to.y - at.y) * i / steps), @"for": @(step) });
      }
      at = to;
      held = events.lastObject;
      since = offset + [e duration] - step;
    } else if (type == SRLiftUp) {
      held = nil;
      add(@{ @"kind": @"release" });
    } else if (scroll) {
      CGVector all = [e deltaVector], done = CGVectorMake(0, 0);
      for (int i = 1; i <= steps; i++) {
        CGVector now = CGVectorMake(round(all.dx * i / steps), round(all.dy * i / steps));
        add(@{ @"kind": @"scroll", @"x": @(at.x), @"y": @(at.y), @"dx": @(now.dx - done.dx), @"dy": @(now.dy - done.dy), @"for": @(step),
               @"phase": @(type == SRScroll ? 0 : i == 1 ? SRBegan : SRChanged) });
        done = now;
      }
      if (type == SRSwipe) {
        add(@{ @"kind": @"scroll", @"x": @(at.x), @"y": @(at.y), @"phase": @(SREnded) });
      }
    } else if (type == SRModifiers) {
      gHeld = flags;
      add(@{ @"kind": @"hold", @"modifiers": @(flags) });
    } else if (type == SRKey) {
      add(@{ @"kind": @"key", @"key": [e key], @"modifiers": @(flags) });
    } else if (type == SRText) {
      add(@{ @"kind": @"text", @"text": [e string] });
    }
  }
  if (moved) {
    add(@{ @"kind": @"hover", @"x": @(at.x), @"y": @(at.y) });
  }
  if (getenv("XCTEST_VERBOSE")) {
    LOG("%s: %lu events", [record description].UTF8String, (unsigned long)events.count);
  }
  return events;
}

// ---------------------------------------------------------------- accessibility
// The app and its web content processes answer accessibility requests over Mach (simns gives each its port). Off the
// main thread: an app can take a while.
static double gTimeout = 60;
static void WithAccessibility(void (^use)(id session)) {
  static id framework, session;
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = dispatch_queue_create("skyroom.accessibility", DISPATCH_QUEUE_SERIAL);
    // what AXRuntime tells the apps testmanagerd is, by its name: they show XCTest more than others
    void (*setClientType)(int client) = dlsym(RTLD_DEFAULT, "AXOverrideRequestingClientType");
    setClientType(2);
    framework = [[NSClassFromString(@"XCTAccessibilityFramework") alloc] initForRemoteAccess];
    session = [[NSClassFromString(@"XCTAutomationSession") alloc] initWithAccessibilityFramework:framework];
  });
  dispatch_async(queue, ^{
    [framework performWithAXTimeout:gTimeout block:^{
      use(session);
    }];
  });
}
// With the element that `element` stands for while SpringBoard hasn't been started: that one, once it is.
static void WithElement(id element, void (^use)(id session, id element, NSError *error)) {
  if (TargetWithPID([element processIdentifier]) != SpringBoard()) {
    WithAccessibility(^(id session) {
      use(session, element, nil);
    });
    return;
  }
  WithSpringBoard(YES, ^(NSError *error) {
    WithAccessibility(^(id session) {
      BOOL placeholder = [element processIdentifier] != SpringBoard().pid;
      use(session, placeholder ? [NSClassFromString(@"XCAccessibilityElement") elementWithProcessIdentifier:SpringBoard().pid] : element, error);
    });
  });
}
static void Ask(int pid, NSDictionary *request, void (^reply)(id, NSError *));
// testmanagerd gives attributes as plain text. By the attributes of an AXAttributedString XCTest tells a placeholder from a value, and has
// none for an empty field.
static NSDictionary *Plain(NSDictionary *attributes) {
  NSMutableDictionary *plain = [attributes mutableCopy];
  for (id attribute in attributes) {
    if ([attributes[attribute] isKindOfClass:NSClassFromString(@"AXAttributedString")]) {
      plain[attribute] = [NSString stringWithString:attributes[attribute]];
    }
  }
  return plain;
}
static void Attributes(id element, NSArray *attributes, void (^reply)(id, NSError *)) {
  if (TARGET_OS_OSX) {
    Ask([element processIdentifier], @{ @"op": @"attributes", @"element": element, @"attributes": attributes }, reply);
    return;
  }
  WithElement(element, ^(id session, id target, NSError *error) {
    NSError *problem = error;
    reply(error ? nil : Plain([session attributesForElement:target attributes:attributes error:&problem]), problem);
  });
}
static NSError *AXError(int e) {
  return e ? Error([NSString stringWithFormat:@"accessibility error %d", e]) : nil;
}

static id ImageOf(NSData *png, double scale) {
  id encoding = [[NSClassFromString(@"XCTImageEncoding") alloc] initWithUniformTypeIdentifier:@"public.png" compressionQuality:1];
  id metadata = [[NSClassFromString(@"XCTImageMetadata") alloc] initWithScale:scale];
  return [[NSClassFromString(@"XCTImage") alloc] initWithData:png encodedIn:encoding metadata:metadata];
}

// ---------------------------------------------------------------- the requests
@interface SRDaemon : NSObject
@end

#if !TARGET_OS_OSX
static NSInteger gDeviceOrientation = 1;   // UIDeviceOrientationPortrait
static NSInteger gAppearance = 1;          // XCUIDeviceAppearanceLight
static CLLocation *gLocation;

// locationd simulates it for every app until it is told to stop.
static void Locate(CLLocation *location, void (^done)(NSError *)) {
  gLocation = location;
  NSMutableDictionary *args = [NSMutableDictionary dictionary];
  if (location) {
    CLLocationCoordinate2D place = location.coordinate;
    [args addEntriesFromDictionary:@{ @"latitude": @(place.latitude), @"longitude": @(place.longitude), @"altitude": @(location.altitude),
                                      @"accuracy": @(location.horizontalAccuracy), @"course": @(location.course), @"speed": @(location.speed) }];
  }
  SRSystem(@"location", args, ^(NSDictionary *answer) {
    done(answer[@"error"]);
  });
}
static void ForgetLocation(void) {
  if (!gLocation) {
    return;
  }
  __block _Atomic BOOL done = NO;
  Locate(nil, ^(NSError *error) {
    done = YES;
  });
  for (NSDate *end = [NSDate dateWithTimeIntervalSinceNow:3]; !done && end.timeIntervalSinceNow > 0;) {
    if (NSThread.isMainThread) {
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
    } else {
      usleep(10000);
    }
  }
}
#endif

@implementation SRDaemon
- (void)_XCT_exchangeCapabilities:(id)capabilities reply:(void (^)(id))reply {
  reply(SRCapabilities());
}

- (void)_XCT_enableAutomationModeWithReply:(void (^)(NSError *))reply {
  reply(nil);
}
- (void)_XCT_loadAccessibilityWithTimeout:(double)timeout reply:(void (^)(BOOL, NSError *))reply {
  reply(YES, nil);
}
- (void)_XCT_setAXTimeout:(double)timeout reply:(void (^)(int))reply {
  gTimeout = timeout;
  reply(0);
}
- (void)_XCT_requestBackgroundAssertionForPID:(int)pid reply:(void (^)(BOOL))reply {
  reply(YES);
}
- (void)_XCT_requestUnsupportedBundleIdentifiersForAutomationSessions:(void (^)(NSSet *, NSError *))reply {
  reply([NSSet set], nil);
}
- (void)_XCT_requestBundleIDForPID:(int)pid reply:(void (^)(NSString *, NSError *))reply {
  SRTarget *t = TargetWithPID(pid);
  reply(t.bundleID, t ? nil : Error([NSString stringWithFormat:@"no app under test has process ID %d", pid]));
}
- (void)_XCT_startMonitoringApplicationWithBundleID:(NSString *)bundleID path:(NSString *)path {
  Report(TargetFor(bundleID, path));
}
- (void)_XCT_startMonitoringApplicationWithBundleID:(NSString *)bundleID {
  Report(TargetFor(bundleID, nil));
}
- (void)_XCT_launchApplicationWithBundleID:(NSString *)bundleID path:(NSString *)path arguments:(NSArray *)arguments
                               environment:(NSDictionary *)environment completion:(void (^)(NSError *))completion {
  SRLaunchApp(bundleID, path, arguments, environment, nil, completion);
}
- (void)_XCT_launchApplicationWithBundleID:(NSString *)bundleID arguments:(NSArray *)arguments environment:(NSDictionary *)environment
                                completion:(void (^)(NSError *))completion {
  SRLaunchApp(bundleID, nil, arguments, environment, nil, completion);
}
- (void)_XCT_terminateApplicationWithBundleID:(NSString *)bundleID pid:(int)pid completion:(void (^)(NSError *))completion {
  Terminate(TargetFor(bundleID, nil), completion);
}
- (void)_XCT_terminateApplicationWithBundleID:(NSString *)bundleID completion:(void (^)(NSError *))completion {
  Terminate(TargetFor(bundleID, nil), completion);
}

// Asks the app `pid` is; `reply` gets its value or an error.
static void Ask(int pid, NSDictionary *request, void (^reply)(id, NSError *)) {
  SRTarget *t = TargetWithPID(pid);
  if (!t) {
    reply(nil, Error([NSString stringWithFormat:@"no app under test has process ID %d", pid]));
    return;
  }
  NSMutableDictionary *q = [request mutableCopy];
  q[@"springboard"] = t == SpringBoard() ? @YES : nil;
  [t.peer send:q reply:^(NSDictionary *answer) {
    if ([q[@"op"] isEqual:@"matches"]) {
      t.noWindow = answer[@"noWindow"];
    }
    reply(answer[@"value"], answer[@"error"]);
  }];
}

- (void)_XCT_requestSnapshotForElement:(id)element attributes:(NSArray *)attributes parameters:(NSDictionary *)parameters
                                 reply:(void (^)(id, NSError *))reply {
  if (TARGET_OS_OSX) {
    NSMutableDictionary *request = [@{ @"op": @"snapshot", @"element": element } mutableCopy];
    [request setValue:attributes forKey:@"attributes"];   // nil: those an element always has
    [request setValue:parameters forKey:@"parameters"];
    Ask([element processIdentifier], request, reply);
    return;
  }
  WithElement(element, ^(id session, id target, NSError *error) {
    NSError *problem = error;
    id snapshot = error ? nil : [session snapshotForElement:target attributes:attributes parameters:parameters timeoutControls:nil error:&problem];
    [snapshot enumerateDescendantsUsingBlock:^(id part) {
      if (CGRectIsNull([part frame])) {   // testmanagerd's XPC message has it as zero
        [part setFrame:CGRectZero];
      }
    }];
    reply(snapshot, problem);
  });
}
- (void)_XCT_fetchSnapshotForElement:(id)element attributes:(NSArray *)attributes parameters:(NSDictionary *)parameters
                               reply:(void (^)(id, NSError *))reply {
  [self _XCT_requestSnapshotForElement:element attributes:attributes parameters:parameters reply:^(id snapshot, NSError *error) {
    id result = snapshot ? [[NSClassFromString(@"XCUIElementSnapshotRequestResult") alloc] initWithRootElementSnapshot:snapshot runtimeIssues:nil] : nil;
    reply(result, error);
  }];
}
- (void)_XCT_fetchAttributes:(NSArray *)attributes forElement:(id)element reply:(void (^)(NSDictionary *, NSError *))reply {
  // Instead of SpringBoard, which would know the apps in front: the app in front, and SpringBoard where it runs.
  BOOL system = [attributes isEqual:@[ @"XC_kAXXCAttributeSystemAppApplication" ]];
  if (system || [attributes isEqual:@[ @"XC_kAXXCAttributeFocusedApplications" ]]) {
    WithSpringBoard(NO, ^(NSError *error) {
      Class cls = NSClassFromString(@"XCAccessibilityElement");
      id front = [cls elementWithProcessIdentifier:Foreground() ? Foreground().pid : getpid()], springBoard = [cls elementWithProcessIdentifier:SpringBoard().pid];
      reply(@{ attributes[0]: system ? springBoard : gLast.springBoard ? @[ springBoard, front ] : @[ front ] }, nil);
    });
    return;
  }
  Attributes(element, attributes, reply);
}
- (void)_XCT_fetchParameterizedAttribute:(NSString *)attribute forElement:(id)element parameter:(id)parameter reply:(void (^)(id, NSError *))reply {
  if ([attribute hasPrefix:@"XC_kAXXCParameterizedAttributeConvertHostedView"]) {   // SpringBoard's, as it hosts the app's scene
    Ask(OnScreen().pid, @{ @"op": @"upright", @"place": [parameter firstObject] }, reply);
    return;
  }
  if (TARGET_OS_OSX) {
    NSMutableDictionary *request = [@{ @"op": @"parameterized", @"element": element, @"attribute": attribute } mutableCopy];
    [request setValue:parameter forKey:@"parameter"];
    Ask([element processIdentifier], request, reply);
    return;
  }
  WithAccessibility(^(id session) {
    NSError *error = nil;
    id value = [session parameterizedAttribute:attribute forElement:element parameter:parameter error:&error];
    reply(value, error);
  });
}
- (void)_XCT_performAccessibilityAction:(int)action onElement:(id)element withValue:(id)value reply:(void (^)(NSError *))reply {
  WithAccessibility(^(id session) {
    int (*perform)(const void *element, int action, CFTypeRef value) = dlsym(RTLD_DEFAULT, "AXUIElementPerformActionWithValue");
    reply(AXError(perform([element AXUIElement], action, (__bridge CFTypeRef)value)));
  });
}
- (void)_XCT_setAttribute:(NSNumber *)attribute value:(id)value element:(id)element reply:(void (^)(BOOL, NSError *))reply {
  WithAccessibility(^(id session) {
    int (*set)(const void *element, CFIndex attribute, CFTypeRef value) = dlsym(RTLD_DEFAULT, "AXUIElementSetAttributeValue");
    NSError *error = AXError(set([element AXUIElement], attribute.integerValue, (__bridge CFTypeRef)value));
    reply(!error, error);
  });
}

- (void)_XCT_synthesizeEvent:(id)record completion:(void (^)(NSError *))completion {
  [self _XCT_synthesizeEvent:record implicitConfirmationInterval:0 completion:completion];
}
- (void)_XCT_synthesizeEvent:(id)record implicitConfirmationInterval:(double)interval completion:(void (^)(NSError *))completion {
  NSError *error = nil;
  NSArray *events = TARGET_OS_OSX ? MacEventsOf(record, &error) : EventsOf(record, &error);
  if (!events) {
    completion(error);
    return;
  }
  BOOL held = [[events valueForKey:@"kind"] isEqual:@[ @"hold" ]];   // without an app too: the next one launched gets to know
  WithSpringBoard(NO, ^(NSError *problem) {
    SRTarget *t = OnScreen();
    if (problem || !t) {
      completion(held ? nil : problem ?: Error(@"no app under test is in the foreground"));
      return;
    }
    BOOL beside = t.springBoard != 0;   // not one that this touch has the app start
    [t.peer send:@{ @"op": @"play", @"events": events } reply:^(NSDictionary *answer) {
      if (answer[@"error"] || !beside) {
        completion(held ? nil : answer[@"error"]);
        return;
      }
      Ask(SpringBoard().pid, @{ @"op": @"handled" }, ^(id value, NSError *failed) {   // the touch may have been on it
        completion(failed);
      });
    }];
  });
}
#if !TARGET_OS_OSX   // of a device
- (void)_XCT_performDeviceEvent:(id)event completion:(void (^)(NSError *))completion {
  if ([event eventPage] != 0x0C || [event usage] != 0x40) {
    completion(Error([NSString stringWithFormat:@"skyroom test has no such button: %@", event]));
    return;
  }
  SRTarget *t = Foreground();   // Home
  if (!t) {
    SRSystem(@"background", @{}, ^(NSDictionary *answer) {   // the runner's own, on screen until the first app is launched
      completion(answer[@"error"]);
    });
    return;
  }
  Background(t, completion);
}
- (void)_XCT_openDefaultApplicationForURL:(NSURL *)url completion:(void (^)(BOOL, NSError *))completion {
  [self open:url with:TargetForURL(url) completion:completion];
}
- (void)_XCT_openURL:(NSURL *)url usingApplication:(NSString *)bundleID completion:(void (^)(BOOL, NSError *))completion {
  [self open:url with:TargetFor(bundleID, nil) completion:completion];
}
- (void)open:(NSURL *)url with:(SRTarget *)t completion:(void (^)(BOOL, NSError *))completion {
  if (!t.path) {
    completion(NO, Error([NSString stringWithFormat:@"no app of the test run opens %@", url]));
    return;
  }
  SRLaunchApp(t.bundleID, nil, nil, nil, nil, ^(NSError *error) {
    if (error) {
      completion(NO, error);
      return;
    }
    [t.peer send:@{ @"op": @"system", @"name": @"openurl", @"args": @{ @"url": url.absoluteString } } reply:^(NSDictionary *answer) {
      completion(!answer[@"error"], answer[@"error"]);
    }];
  });
}
// Asked of an iPhone Duo: the screen in use is always the first.
- (void)_XCT_requestScreenIdentifiersWithReply:(void (^)(NSArray<NSNumber *> *, NSError *))reply {
  reply(@[ @1 ], nil);
}
// The picture of the app in front, else of the runner: what the screen would show. One that just started is given time to
// draw.
- (void)_XCT_requestScreenshot:(id)request withReply:(void (^)(id, NSError *))reply {
  SRTarget *t = OnScreen();
  CGRect rect = [request rect];
  void (^take)(NSNumber *, NSError *) = ^(NSNumber *orientation, NSError *noOrientation) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSDictionary *answer;
      NSDate *end = [NSDate dateWithTimeIntervalSinceNow:20];
      while (!(answer = AskSkyRoom(@{ @"action": @"screenshot", @"instance": @(t ? t.pid : getpid()).stringValue }))[@"png"] &&
             t.state != SRNotRunning && end.timeIntervalSinceNow > 0) {
        usleep(50000);
      }
      double scale = [[NSClassFromString(@"UIScreen") valueForKeyPath:@"mainScreen.scale"] doubleValue];
      NSData *png = answer[@"png"] ? SRScreenshotOnDisplay(answer[@"png"], rect, scale, orientation.integerValue) : nil;
      if (!png) {
        reply(nil, Error(answer[@"error"] ?: @"nothing of the screen is in the rectangle of the screenshot"));
        return;
      }
      reply(ImageOf(png, scale), nil);
    });
  };
  if (t) {
    Ask(t.pid, @{ @"op": @"orientation" }, take);
  } else {
    take(nil, nil);
  }
}
#endif

#if TARGET_OS_OSX
- (void)_XCT_bundleIdentifierForApplicationAtURL:(NSURL *)url completion:(void (^)(NSString *, NSError *))completion {
  NSString *identifier = [NSBundle bundleWithURL:url].bundleIdentifier;
  completion(identifier, identifier ? nil : Error([NSString stringWithFormat:@"there is no app at %@", url.path]));
}
- (void)_XCT_requestCurrentKeyboardModifierFlagsWithReply:(void (^)(NSUInteger, NSError *))reply {
  reply(gHeld, nil);
}
- (void)_XCT_requestElementAtPoint:(CGPoint)point reply:(void (^)(id, NSError *))reply {
  Ask(Foreground().pid, @{ @"op": @"at", @"x": @(point.x), @"y": @(point.y) }, reply);
}
- (void)_XCT_performAccessibilityAction:(NSString *)action onElement:(id)element value:(id)value reply:(void (^)(NSError *))reply {
  Ask([element processIdentifier], @{ @"op": @"action", @"action": action, @"element": element }, ^(id none, NSError *error) {
    reply(error);
  });
}
- (void)_XCT_requestScreenshot:(id)request withReply:(void (^)(id, NSError *))reply {
  if (CGRectIsEmpty([request rect]) && [request screenID] != CGMainDisplayID()) {
    reply(nil, Error(@"skyroom test takes pictures only of the first display in a macOS app"));
    return;
  }
  Ask(Foreground().pid, @{ @"op": @"picture", @"rect": @([request rect]) }, ^(NSDictionary *picture, NSError *error) {
    reply(picture ? ImageOf(picture[@"png"], [picture[@"scale"] doubleValue]) : nil, error);
  });
}
- (void)_XCT_performWhenMenuOpens:(id)element block:(void (^)(void))block {
  Ask([element processIdentifier], @{ @"op": @"menuOpens" }, ^(id value, NSError *error) {
    block();
  });
}
// No window of another app is ever over a hidden one.
- (void)_XCT_requestElementsPotentiallyInterruptingElement:(id)element targetFrame:(CGRect)frame applicationIsForeground:(BOOL)front
                                                     reply:(void (^)(NSArray *, NSError *))reply {
  reply(@[], nil);
}
- (void)_XCT_registerForAXNotificationsForApplicationWithPID:(int)pid timeout:(double)timeout completion:(void (^)(BOOL, NSError *))completion {
  completion(YES, nil);
}
- (void)_XCT_unregisterForAXNotificationsForApplicationWithPID:(int)pid {
}
#endif
// What the app posts for user interface testing: the runner waits for none of it.
- (void)_XCT_registerForAccessibilityNotification:(int)notification reply:(void (^)(NSNumber *, NSError *))reply {
  reply(@(notification), nil);
}
- (void)_XCT_unregisterForAccessibilityNotification:(int)notification withRegistrationToken:(NSNumber *)token reply:(void (^)(NSError *))reply {
  reply(nil);
}
- (void)_XCT_setLocalizableStringsDataGatheringEnabled:(BOOL)enabled reply:(void (^)(BOOL, NSError *))reply {
  reply(YES, nil);
}
- (void)_XCT_syncCrashReporterWithReply:(void (^)(NSError *))reply {
  reply(nil);
}
- (void)_XCT_postTelemetryData:(NSData *)data reply:(void (^)(NSError *))reply {
  reply(nil);
}

#if !TARGET_OS_OSX
- (void)_XCT_getInterfaceOrientationWithCompletion:(void (^)(NSNumber *, NSError *))completion {
  Ask(Foreground().pid, @{ @"op": @"orientation" }, ^(NSNumber *orientation, NSError *error) {
    completion(orientation ?: @1, nil);
  });
}
- (void)_XCT_getDeviceOrientationWithCompletion:(void (^)(NSNumber *, NSError *))completion {
  completion(@(gDeviceOrientation), nil);
}
- (void)_XCT_updateDeviceOrientation:(NSInteger)orientation completion:(void (^)(NSError *))completion {
  gDeviceOrientation = orientation;
  NSArray *names = @[ @"portrait", @"portrait-upside-down", @"landscape-left", @"landscape-right" ];   // UIDeviceOrientation from 1
  if (orientation < 1 || orientation > (NSInteger)names.count) {
    completion(nil);   // unknown or lying flat: the interface stays
    return;
  }
  Set(@{ @"orientation": names[orientation - 1] }, completion);
}
- (void)_XCT_getHingeAngleWithCompletion:(void (^)(NSNumber *, NSError *))completion {
  completion(@(gHingeAngle), nil);
}
// The app gets the nearest of the postures that SkyRoom has. SpringBoard is there only for a closed phone (settings.m).
- (void)_XCT_setHingeAngle:(double)angle completion:(void (^)(NSError *))completion {
  static dispatch_once_t once;
  dispatch_once(&once, ^{   // XCTest turns the places of elements by the size of the display that they say they are on, the first
    SRReplaceMethod(NSClassFromString(@"XCUILocalDeviceScreenDataSource"), NSSelectorFromString(@"_displayWithIdentifier:"), ^id(id self, long long identifier) {
      return [NSClassFromString(@"CADisplay") valueForKey:@"displays"][gHingeAngle != 0];
    });
  });
  double degrees = angle * 180 / M_PI;
  NSString *posture = degrees < 65 ? @"closed" : degrees < 155 ? @"partially-open" : @"open";
  double nearest = [@{ @"closed": @0, @"partially-open": @(130 * M_PI / 180), @"open": @(M_PI) }[posture] doubleValue];
  if (nearest == gHingeAngle) {
    completion(nil);
    return;
  }
  WithSpringBoard(NO, ^(NSError *error) {
    if (gLast.state == SRBackground || gAlert) {
      completion(Error(@"skyroom test folds the iPhone Duo only while the app under test is in front, without an alert of iOS over it"));
      return;
    }
    gHingeAngle = nearest;
    Set(@{ @"posture": posture, @"springboard": gHingeAngle ? @"off" : @"on" }, completion);
  });
}
// Ends the app, as iOS does. It forgets the answer when it is launched again (system/privacy.m).
- (void)_XCT_resetAuthorizationStatusForBundleIdentifier:(NSString *)bundleID resourceIdentifier:(NSString *)resource reply:(void (^)(BOOL, NSError *))reply {
  NSArray *known = @[ @"Contacts", @"Photos", @"Microphone", @"Camera", @"Location" ];
  NSUInteger i = [known indexOfObjectPassingTest:^BOOL(NSString *name, NSUInteger k, BOOL *stop) {
    return [resource isEqual:[NSString stringWithFormat:@"XCTProtectedResource%@Identifier", name]];
  }];
  if (i == NSNotFound) {
    reply(NO, Error([NSString stringWithFormat:@"skyroom test can't reset %@, only contacts, photos, microphone, camera and location", resource]));
    return;
  }
  SRTarget *t = TargetFor(bundleID, nil);
  t.forgotten = [t.forgotten ?: @[] arrayByAddingObject:[known[i] lowercaseString]];
  Terminate(t, ^(NSError *error) {
    reply(YES, nil);
  });
}
- (void)_XCT_getAppearanceModeWithReply:(void (^)(NSInteger, NSError *))reply {
  reply(gAppearance, nil);
}
- (void)_XCT_updateAppearanceMode:(NSInteger)appearance completion:(void (^)(NSError *))completion {
  gAppearance = appearance == 2 ? 2 : 1;
  Set(@{ @"appearance": gAppearance == 2 ? @"dark" : @"light" }, completion);
}
- (void)_XCT_getSimulatedLocationWithReply:(void (^)(id, NSError *))reply {
  reply(gLocation, nil);
}
- (void)_XCT_setSimulatedLocation:(CLLocation *)location reply:(void (^)(NSError *))reply {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    atexit(ForgetLocation);
  });
  Locate(location, reply);
}
- (void)_XCT_clearSimulatedLocationWithReply:(void (^)(NSError *))reply {
  Locate(nil, reply);
}
#endif
- (void)_XCT_requestPressureEventsSupported:(void (^)(BOOL, NSError *))reply {
  reply(NO, nil);
}
- (void)_XCT_checkForContinuityWithReply:(void (^)(NSNumber *, NSError *))reply {
  reply(@NO, nil);
}

// Everything else fails with an error that says so, instead of leaving the test waiting.
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
  Protocol *channel = objc_getProtocol("XCTMessagingChannel_RunnerToDaemon");
  struct objc_method_description d = protocol_getMethodDescription(channel, sel, YES, YES);
  return d.types ? [NSMethodSignature signatureWithObjCTypes:d.types] : [super methodSignatureForSelector:sel];
}
- (BOOL)respondsToSelector:(SEL)sel {
  return [super respondsToSelector:sel] || protocol_getMethodDescription(objc_getProtocol("XCTMessagingChannel_RunnerToDaemon"), sel, YES, YES).name;
}
extern const char *_Block_signature(void *block);
- (void)forwardInvocation:(NSInvocation *)inv {
  NSString *message = [NSString stringWithFormat:@"skyroom test doesn't support %s", sel_getName(inv.selector)];
  LOG("%s", message.UTF8String);
  NSUInteger last = inv.methodSignature.numberOfArguments - 1;
  if (strcmp([inv.methodSignature getArgumentTypeAtIndex:last], "@?")) {
    return;
  }
  __unsafe_unretained id block;
  [inv getArgument:&block atIndex:last];
  if (!block) {
    return;
  }
  NSMethodSignature *types = [NSMethodSignature signatureWithObjCTypes:_Block_signature((__bridge void *)block)];
  NSInvocation *reply = [NSInvocation invocationWithMethodSignature:types];
  NSError *error = Error(message);
  [reply retainArguments];
  if (types.numberOfArguments > 1 && [types getArgumentTypeAtIndex:types.numberOfArguments - 1][0] == '@') {
    [reply setArgument:&error atIndex:types.numberOfArguments - 1];
  }
  [reply invokeWithTarget:block];
}
@end

// ---------------------------------------------------------------- the app's automation session
// What XCTRunnerAutomationSession sends to the XCTAutomationSession in the app over XPC; here it goes to target.m.
@interface SRAutomationSession : NSObject
@property int pid;
@property BOOL waits;   // a synchronous proxy: replies before it returns
@end
@implementation SRAutomationSession
- (void)wait:(void (^)(void (^done)(id, NSError *)))work reply:(void (^)(id, NSError *))reply {
  if (!self.waits) {
    work(reply);
    return;
  }
  __block id value;
  __block NSError *error;
  dispatch_semaphore_t answered = dispatch_semaphore_create(0);
  work(^(id v, NSError *e) {
    value = v;
    error = e;
    dispatch_semaphore_signal(answered);
  });
  dispatch_semaphore_wait(answered, DISPATCH_TIME_FOREVER);
  reply(value, error);
}
- (void)ask:(NSDictionary *)request reply:(void (^)(id, NSError *))reply {
  [self wait:^(void (^done)(id, NSError *)) {
    Ask(self.pid, request, done);
  } reply:reply];
}
- (void)fetchMatchesForQuery:(id)query reply:(void (^)(id, NSError *))reply {
  [self wait:^(void (^done)(id, NSError *)) {
    if (TargetWithPID(self.pid) != SpringBoard()) {
      Ask(self.pid, @{ @"op": @"matches", @"query": query }, done);
      return;
    }
    WithElement([query rootElement], ^(id session, id root, NSError *error) {
      if (error) {
        done(nil, error);
        return;
      }
      [query setValue:root forKey:@"rootElement"];
      self.pid = [root processIdentifier];
      Ask(self.pid, @{ @"op": @"matches", @"query": query }, done);
    });
  } reply:^(id results, NSError *error) {
    TargetWithPID(self.pid).found = results;
    reply(results, error);
  }];
}
- (void)attributesForElement:(id)element attributes:(NSArray *)attributes reply:(void (^)(NSDictionary *, NSError *))reply {
  [self wait:^(void (^done)(id, NSError *)) {
    Attributes(element, attributes, done);
  } reply:reply];
}
- (void)notifyWhenMainRunLoopIsIdle:(void (^)(id, NSError *))reply {
  [self ask:@{ @"op": @"idle" } reply:reply];
}
- (void)notifyWhenAnimationsAreIdle:(void (^)(id, NSError *))reply {
  [self ask:@{ @"op": @"animationsIdle" } reply:reply];
}
- (void)detectRuntimeIssuesForOSLogFaultIssues:(BOOL)faults mainThreadCheckerIssues:(BOOL)checker {
}
@end

// ---------------------------------------------------------------- an Xcode that SkyRoom doesn't know
#if TARGET_OS_OSX
void SRCheckXCTest(void) {
  static const struct { const char *class, *types, *selectors[7]; } used[] = {
    { "XCTAutomationSession", "@@:@", { "initWithAccessibilityFramework:" } },
    { "XCTAutomationSession", "@@:@@@@^@", { "snapshotForElement:attributes:parameters:timeoutControls:error:" } },
    { "XCTAutomationSession", "@@:@@^@", { "attributesForElement:attributes:error:" } },
    { "XCTAutomationSession", "@@:@@@^@", { "parameterizedAttribute:forElement:parameter:error:" } },
    { "XCTAutomationSession", "v@:@@?", { "fetchMatchesForQuery:reply:" } },
    { "XCTAutomationSession", "v@:@?", { "notifyWhenMainRunLoopIsIdle:", "notifyWhenAnimationsAreIdle:" } },
    { "XCTAccessibilityFramework", "@@:", { "initForLocalAccess" } },
    { "+XCTAutomationSession", "@@:", { "capabilitiesBuilder" } },
    { "XCTRunnerAutomationSession", "@@:@i@", { "initWithConnection:pid:remoteInterfaceCapabilities:" } },
    { "XCTRunnerDaemonSession", "v@:@", { "_XCT_applicationDidUpdateState:" } },
    { "XCTApplicationStateSnapshot", "@@:@@QiQQ@", { "initWithBundleID:path:runState:processID:activationPolicy:eventID:processName:" } },
    { "XCUIElementSnapshotRequestResult", "@@:@@", { "initWithRootElementSnapshot:runtimeIssues:" } },
    { "+XCAccessibilityElement", "@@:i", { "elementWithProcessIdentifier:" } },
    { "+XCAccessibilityElement", "@@:@", { "elementWithAXUIElement:" } },
    { "XCAccessibilityElement", "i@:", { "processIdentifier" } },
    { "XCAccessibilityElement", "^{__AXUIElement=}@:", { "AXUIElement" } },
    { "XCSynthesizedEventRecord", "@@:", { "name", "eventPaths" } },
    { "XCPointerEventPath", "@@:", { "pointerEvents" } },
    { "XCPointerEvent", "Q@:", { "eventType", "buttonType", "clickCount", "keyModifierFlags" } },
    { "XCPointerEvent", "{CGPoint=dd}@:", { "coordinate", "destination" } },
    { "XCPointerEvent", "B@:", { "mergeModifierFlagsWithCurrentFlags" } },
    { "XCPointerEvent", "d@:", { "offset", "duration" } },
    { "XCPointerEvent", "{CGVector=dd}@:", { "deltaVector" } },
    { "XCPointerEvent", "@@:", { "key", "string" } },
    { "XCTScreenshotRequest", "{CGRect={CGPoint=dd}{CGSize=dd}}@:", { "rect" } },
    { "XCTScreenshotRequest", "q@:", { "screenID" } },
    { "XCTImageEncoding", "@@:@d", { "initWithUniformTypeIdentifier:compressionQuality:" } },
    { "XCTImageMetadata", "@@:d", { "initWithScale:" } },
    { "XCTImage", "@@:@@@", { "initWithData:encodedIn:metadata:" } },
  };
  for (size_t i = 0; i < sizeof used / sizeof *used; i++) {
    BOOL ofClass = *used[i].class == '+';
    Class class = objc_getClass(used[i].class + ofClass);
    for (const char *const *name = used[i].selectors; *name; name++) {
      SRNeedMethod(ofClass ? object_getClass(class) : class, sel_registerName(*name), used[i].types);
    }
  }
  unsigned count;
  Method *answered = class_copyMethodList(SRDaemon.class, &count);
  for (unsigned i = 0; i < count; i++) {
    SEL message = method_getName(answered[i]);
    const char *types = protocol_getMethodDescription(objc_getProtocol("XCTMessagingChannel_RunnerToDaemon"), message, YES, YES).types;
    if (types) {   // one that SkyRoom doesn't know fails when XCTest sends it (forwardInvocation:)
      SRNeedMethod(SRDaemon.class, message, types);
    }
  }
  free(answered);
}
#endif

// ---------------------------------------------------------------- connections
// XCTEST_VERBOSE=1: every request to testmanagerd and the app's automation session in the runner's output.
@interface SRLoggingProxy : NSProxy
@property(strong) id object;
@end
@implementation SRLoggingProxy
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
  return [self.object methodSignatureForSelector:sel];
}
- (void)forwardInvocation:(NSInvocation *)inv {
  LOG("%s", sel_getName(inv.selector));
  [inv invokeWithTarget:self.object];
}
- (BOOL)respondsToSelector:(SEL)sel {
  return [self.object respondsToSelector:sel];
}
@end
static id Logged(id object) {
  if (!getenv("XCTEST_VERBOSE")) {
    return object;
  }
  SRLoggingProxy *p = [SRLoggingProxy alloc];
  p.object = object;
  return p;
}

// As much of NSXPCConnection as XCTest uses.
@interface SRConnection : NSObject
@property(strong) id remoteObjectInterface, exportedInterface, exportedObject;
@property(copy) dispatch_block_t interruptionHandler, invalidationHandler;
@property(strong) id remoteObjectProxy, synchronousProxy;
@end
@implementation SRConnection
- (id)remoteObjectProxyWithErrorHandler:(void (^)(NSError *))handler {
  return self.remoteObjectProxy;
}
- (id)synchronousRemoteObjectProxyWithErrorHandler:(void (^)(NSError *))handler {
  return self.synchronousProxy ?: self.remoteObjectProxy;
}
- (void)resume {
}
- (void)suspend {
}
- (void)invalidate {
}
@end

static SRConnection *Connection(void) {
  static SRConnection *connection;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    connection = [SRConnection new];
    connection.remoteObjectProxy = Logged([SRDaemon new]);
  });
  return connection;
}
id SRDaemonConnection(void) {
  return Connection();
}

id SRAutomationSessionForPID(int pid) {
  SRConnection *connection = [SRConnection new];
  SRAutomationSession *session = [SRAutomationSession new], *waiting = [SRAutomationSession new];
  session.pid = waiting.pid = pid;
  waiting.waits = YES;
  connection.remoteObjectProxy = Logged(session);
  connection.synchronousProxy = Logged(waiting);
  // the app loads the same XCTAutomationSupport, so it can do what this one says
  id capabilities = [[NSClassFromString(@"XCTAutomationSession") capabilitiesBuilder] capabilities];
  return [[NSClassFromString(@"XCTRunnerAutomationSession") alloc] initWithConnection:connection pid:pid remoteInterfaceCapabilities:capabilities];
}
