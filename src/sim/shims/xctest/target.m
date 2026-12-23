// target.m — in the app a UI test tests (daemon.m starts it): answers the runner with what testmanagerd would get from
// the app over accessibility. XCTAutomationSupport, XCTest's own library, makes the snapshots and evaluates the queries
// on them here, in the app; touches and text go in through app.dylib's input modules.
#import "xctest.h"
#import "spi.h"
#import "peer.h"
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <fcntl.h>

// app.dylib's (hid.h, textinput.h)
static void (*TouchFinger)(int finger, int phase, float x, float y);
static void (*KeyUsage)(uint32_t usage, bool down);
static void (*AfterKeys)(dispatch_block_t);
static bool (*TextInsert)(NSString *);

static id gSession;       // XCTAutomationSession
static id gFramework;     // its XCTAccessibilityFramework
static SRPeer *gRunner;

// UIKit's accessibility support, as ax.m's SREnsureAX loads it: without it SwiftUI has no elements.
static void LoadAccessibility(void) {
  int (*get)(void) = dlsym(RTLD_DEFAULT, "_AXSApplicationAccessibilityEnabled");
  void (*set)(int) = dlsym(RTLD_DEFAULT, "_AXSApplicationAccessibilitySetEnabled");
  BOOL was = get();
  set(1);
  ((void (*)(id, SEL))[UIApplication.sharedApplication methodForSelector:@selector(_updateApplicationAccessibility)])(UIApplication.sharedApplication, @selector(_updateApplicationAccessibility));
  set(was);
}

static NSDictionary *Answer(id value, NSError *error) {
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  d[@"value"] = value;
  d[@"error"] = value ? nil : error ?: [NSError errorWithDomain:@"SimRun" code:2 userInfo:@{ NSLocalizedDescriptionKey: @"the app gave no answer" }];
  return d;
}

// ---------------------------------------------------------------- input
// The key that types `c`, 0 if it is text.
static uint32_t UsageForCharacter(unichar c) {
  switch (c) {
    case '\b':
      return 0x2A;
    case '\r':
    case '\n':
      return 0x28;
    case '\t':
      return 0x2B;
    case 0x1B:
      return 0x29;
    case 0x7F:
    case 0xF728:
      return 0x4C;
    case 0xF700:
      return 0x52;
    case 0xF701:
      return 0x51;
    case 0xF702:
      return 0x50;
    case 0xF703:
      return 0x4F;
  }
  return 0;
}

// Plays { offset, finger, phase, x, y }, { offset, text } and { offset, key, modifiers } events at their times.
static void Play(NSArray<NSDictionary *> *events, NSUInteger i, dispatch_time_t start, dispatch_block_t done) {
  if (i == events.count) {
    AfterKeys(done);
    return;
  }
  NSDictionary *e = events[i];
  dispatch_after(dispatch_time(start, (int64_t)([e[@"offset"] doubleValue] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if (e[@"phase"]) {
      TouchFinger([e[@"finger"] intValue], [e[@"phase"] intValue], [e[@"x"] floatValue], [e[@"y"] floatValue]);
    }
    [e[@"text"] enumerateSubstringsInRange:NSMakeRange(0, [e[@"text"] length]) options:NSStringEnumerationByComposedCharacterSequences
                                usingBlock:^(NSString *c, NSRange r, NSRange enclosing, BOOL *stop) {
                                  uint32_t usage = c.length == 1 ? UsageForCharacter([c characterAtIndex:0]) : 0;
                                  if (usage) {
                                    KeyUsage(usage, true);
                                    KeyUsage(usage, false);
                                  } else {
                                    AfterKeys(^{
                                      TextInsert(c);
                                    });
                                  }
                                }];
    Play(events, i + 1, start, done);
  });
}

// ---------------------------------------------------------------- the runner's requests
static void Serve(NSDictionary *q, SRReply reply) {
  NSString *op = q[@"op"];
  __block NSError *error = nil;
  if ([op isEqual:@"snapshot"]) {
    reply(Answer([gSession snapshotForElement:q[@"element"] attributes:q[@"attributes"] parameters:q[@"parameters"] timeoutControls:nil error:&error], error));
  } else if ([op isEqual:@"attributes"]) {
    reply(Answer([gSession attributesForElement:q[@"element"] attributes:q[@"attributes"] error:&error], error));
  } else if ([op isEqual:@"parameterized"]) {
    reply(Answer([gSession parameterizedAttribute:q[@"attribute"] forElement:q[@"element"] parameter:q[@"parameter"] error:&error], error));
  } else if ([op isEqual:@"matches"]) {
    [gSession fetchMatchesForQuery:q[@"query"] reply:^(id results, NSError *e) {
      reply(Answer(results, e));
    }];
  } else if ([op isEqual:@"idle"]) {
    [gSession notifyWhenMainRunLoopIsIdle:^(id value, NSError *e) {
      reply(@{});
    }];
  } else if ([op isEqual:@"animationsIdle"]) {
    [gSession notifyWhenAnimationsAreIdle:^(id value, NSError *e) {
      reply(@{});
    }];
  } else if ([op isEqual:@"play"]) {
    Play(q[@"events"], 0, DISPATCH_TIME_NOW, ^{
      reply(@{});
    });
  } else if ([op isEqual:@"scene"]) {
    SRSetScene([q[@"foreground"] boolValue], [q[@"orientation"] longValue]);
    reply(@{});
  } else {
    reply(Answer(nil, [NSError errorWithDomain:@"SimRun" code:3 userInfo:@{ NSLocalizedDescriptionKey: [@"unknown request " stringByAppendingString:op] }]));
  }
}

static void Start(int fd, NSString *support) {
  LoadAccessibility();
  if (!dlopen(support.fileSystemRepresentation, RTLD_NOW)) {
    LOG("%s", dlerror());
    return;
  }
  TouchFinger = dlsym(RTLD_DEFAULT, "SRHIDTouchFinger");
  KeyUsage = dlsym(RTLD_DEFAULT, "SRHIDKeyUsage");
  AfterKeys = dlsym(RTLD_DEFAULT, "SRHIDAfterKeys");
  TextInsert = dlsym(RTLD_DEFAULT, "SRTextInsert");
  gFramework = [[NSClassFromString(@"XCTAccessibilityFramework") alloc] initForLocalAccess];
  gSession = [[NSClassFromString(@"XCTAutomationSession") alloc] initWithAccessibilityFramework:gFramework];
  gRunner = [[SRPeer alloc] initWithSocket:fd handler:^(NSDictionary *request, SRReply reply) {
    Serve(request, reply);
  } closed:^{
    exit(0);
  }];
  [gRunner send:@{ @"op": @"ready" } reply:^(NSDictionary *r) {}];
}

// Foreground or background, and the interface orientation (UIInterfaceOrientation; 0: as it is).
void SRSetScene(BOOL foreground, long orientation) {
  dispatch_async(dispatch_get_main_queue(), ^{
    static long current = 1;
    current = orientation ?: current;
    void (*update)(CGFloat width, CGFloat height, BOOL foreground, long orientation) = dlsym(RTLD_DEFAULT, "SRScenesUpdate");
    CGSize size = UIScreen.mainScreen.fixedCoordinateSpace.bounds.size;
    update(size.width, size.height, foreground, current);
  });
}

// The socket to the runner is this process's standard input.
__attribute__((constructor)) static void SRXCTestTargetStart(void) {
  const char *path = getenv("SIMRUN_AUTOMATION_SUPPORT");
  if (!path) {
    return;
  }
  NSString *support = @(path);
  unsetenv("SIMRUN_AUTOMATION_SUPPORT");   // this process's, not its helpers'
  int fd = fcntl(0, F_DUPFD_CLOEXEC, 3), null = open("/dev/null", O_RDONLY);
  dup2(null, 0);
  close(null);
  __block id token = [NSNotificationCenter.defaultCenter addObserverForName:@"UIApplicationDidBecomeActiveNotification" object:nil queue:nil usingBlock:^(NSNotification *n) {
    if (token) {
      [NSNotificationCenter.defaultCenter removeObserver:token];
      token = nil;
      Start(fd, support);
    }
  }];
}
