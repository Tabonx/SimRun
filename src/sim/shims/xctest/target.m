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

// AXRuntime's
static int (*PerformAction)(const void *element, int action, CFTypeRef value);
static void (*SetRequestingClient)(int client);
static int (*SetAttribute)(const void *element, CFIndex attribute, CFTypeRef value);

static id gSession;       // XCTAutomationSession
static id gFramework;     // its XCTAccessibilityFramework
static SRPeer *gRunner;

// What testmanagerd has switched on in the system while UI tests run: UIKit and SwiftUI look as the app starts.
// The settings are the profile's, so they go back once the app has started.
static void SetAccessibility(BOOL on) {
  static int application, automation;
  int (*applicationEnabled)(void) = dlsym(RTLD_DEFAULT, "_AXSApplicationAccessibilityEnabled");
  int (*automationEnabled)(void) = dlsym(RTLD_DEFAULT, "_AXSAutomationEnabled");
  void (*setApplication)(int) = dlsym(RTLD_DEFAULT, "_AXSApplicationAccessibilitySetEnabled");
  void (*setAutomation)(int) = dlsym(RTLD_DEFAULT, "_AXSSetAutomationEnabled");
  if (on) {
    application = applicationEnabled();
    automation = automationEnabled();
  }
  setApplication(on || application);
  setAutomation(on || automation);
}

static NSDictionary *Answer(id value, NSError *error) {
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  d[@"value"] = value;
  d[@"error"] = value ? nil : error ?: [NSError errorWithDomain:@"SimRun" code:2 userInfo:@{ NSLocalizedDescriptionKey: @"the app gave no answer" }];
  return d;
}

// ---------------------------------------------------------------- input
// The key that types `c`, 0 if there is none.
static uint32_t UsageForCharacter(unichar c) {
  if (c >= 'a' && c <= 'z') {
    return 0x04 + c - 'a';
  }
  if (c >= '1' && c <= '9') {
    return 0x1E + c - '1';
  }
  switch (c) {
    case '0':
      return 0x27;
    case ' ':
      return 0x2C;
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

// XCUIElement.KeyModifierFlags: caps lock, shift, control, option, command
static void SetModifiers(NSUInteger flags) {
  static const uint32_t usages[] = { 0x39, 0xE1, 0xE0, 0xE2, 0xE3 };
  static NSUInteger current;
  for (int i = 0; i < 5; i++) {
    if ((flags ^ current) & 1u << i) {
      KeyUsage(usages[i], flags & 1u << i);
    }
  }
  current = flags;
}
static void TypeKey(uint32_t usage) {
  KeyUsage(usage, true);
  KeyUsage(usage, false);
}
// Characters go in as text; Return, Delete and the like are keys.
static void Type(NSString *text) {
  [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences
                        usingBlock:^(NSString *c, NSRange r, NSRange enclosing, BOOL *stop) {
                          unichar first = [c characterAtIndex:0];
                          BOOL key = c.length == 1 && (first < ' ' || first == 0x7F || first >= 0xF700);
                          if (key && UsageForCharacter(first)) {
                            TypeKey(UsageForCharacter(first));
                          } else {
                            AfterKeys(^{
                              TextInsert(c);
                            });
                          }
                        }];
}

// Plays { offset, finger, phase, x, y }, { offset, text }, { offset, modifiers }
// and { offset, key, modifiers } events at their times.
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
    if (e[@"modifiers"] && !e[@"key"]) {
      SetModifiers([e[@"modifiers"] unsignedIntegerValue]);
    }
    if ([e[@"key"] length]) {
      SetModifiers([e[@"modifiers"] unsignedIntegerValue]);
      TypeKey(UsageForCharacter([[e[@"key"] lowercaseString] characterAtIndex:0]));
      SetModifiers(0);
    }
    if (e[@"text"]) {
      Type(e[@"text"]);
    }
    Play(events, i + 1, start, done);
  });
}

// ---------------------------------------------------------------- the app and its scene
static UIWindowScene *MainScene(void) {
  for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
    if ([s isKindOfClass:UIWindowScene.class]) {
      return (UIWindowScene *)s;
    }
  }
  return nil;
}
static BOOL CanRotateTo(long orientation) {
  UIWindow *w = MainScene().keyWindow ?: MainScene().windows.firstObject;
  UIInterfaceOrientationMask mask = [UIApplication.sharedApplication supportedInterfaceOrientationsForWindow:w];
  UIViewController *root = w.rootViewController;
  return orientation >= 1 && orientation <= 4 && (mask & (root ? root.supportedInterfaceOrientations : mask) & 1u << orientation);
}
// UIKit takes a scene's new settings on the main thread, after FrontBoard's queue has passed them on.
static void WhenSettled(SRReply reply, NSDictionary *answer) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    reply(answer);
  });
}
// As FrontBoard's action would arrive: scene:openURLContexts: or application:openURL:options:.
static void OpenURL(NSURL *url) {
  id options = [[NSClassFromString(@"UISceneOpenURLOptions") alloc] _initWithSourceApplication:nil processHandle:nil annotation:nil openInPlace:NO];
  id action = [[NSClassFromString(@"UIOpenURLAction") alloc] initWithURL:url openURLOptions:options workspaceOriginatingProcess:nil responder:nil];
  UIWindowScene *scene = MainScene();
  [(id)[NSClassFromString(@"_UISceneOpenURLBSActionsHandler") new] _respondToActions:[NSSet setWithObject:action] forFBSScene:[(id)scene _FBSScene]
                                                                          inUIScene:scene fromTransitionContext:nil];
}

static NSDictionary *AXAnswer(int e) {
  return Answer(e ? nil : @YES, [NSError errorWithDomain:@"SimRun" code:e userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"accessibility error %d", e] }]);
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
  } else if ([op isEqual:@"action"]) {
    reply(AXAnswer(PerformAction([q[@"element"] AXUIElement], [q[@"action"] intValue], (__bridge CFTypeRef)q[@"value"])));
  } else if ([op isEqual:@"set"]) {
    reply(AXAnswer(SetAttribute([q[@"element"] AXUIElement], [q[@"attribute"] integerValue], (__bridge CFTypeRef)q[@"value"])));
  } else if ([op isEqual:@"scene"]) {
    SRSetScene([q[@"foreground"] boolValue], 0);
    WhenSettled(reply, @{});
  } else if ([op isEqual:@"orientation"]) {
    reply(Answer(@(MainScene().interfaceOrientation), nil));
  } else if ([op isEqual:@"rotate"]) {
    if (CanRotateTo([q[@"orientation"] longValue])) {
      SRSetScene(YES, [q[@"orientation"] longValue]);
    }
    WhenSettled(reply, @{ @"value": @YES });
  } else if ([op isEqual:@"open"]) {
    OpenURL(q[@"url"]);
    WhenSettled(reply, @{});
  } else {
    reply(Answer(nil, [NSError errorWithDomain:@"SimRun" code:3 userInfo:@{ NSLocalizedDescriptionKey: [@"unknown request " stringByAppendingString:op] }]));
  }
}

static void Start(int fd, NSString *support) {
  SetAccessibility(NO);
  if (!dlopen(support.fileSystemRepresentation, RTLD_NOW)) {
    LOG("%s", dlerror());
    return;
  }
  TouchFinger = dlsym(RTLD_DEFAULT, "SRHIDTouchFinger");
  KeyUsage = dlsym(RTLD_DEFAULT, "SRHIDKeyUsage");
  AfterKeys = dlsym(RTLD_DEFAULT, "SRHIDAfterKeys");
  TextInsert = dlsym(RTLD_DEFAULT, "SRTextInsert");
  SetRequestingClient = dlsym(RTLD_DEFAULT, "_AXSetRequestingClient");
  PerformAction = dlsym(RTLD_DEFAULT, "AXUIElementPerformActionWithValue");
  SetAttribute = dlsym(RTLD_DEFAULT, "AXUIElementSetAttributeValue");
  gFramework = [[NSClassFromString(@"XCTAccessibilityFramework") alloc] initForLocalAccess];
  gSession = [[NSClassFromString(@"XCTAutomationSession") alloc] initWithAccessibilityFramework:gFramework];
  gRunner = [[SRPeer alloc] initWithSocket:fd handler:^(NSDictionary *request, SRReply reply) {
    dispatch_async(dispatch_get_main_queue(), ^{   // UIKit's thread, and XCTAutomationSupport's
      SetRequestingClient(2);   // XCTest: others aren't told every accessibility identifier
      Serve(request, reply);
    });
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
  SetAccessibility(YES);
  __block id token = [NSNotificationCenter.defaultCenter addObserverForName:@"UIApplicationDidBecomeActiveNotification" object:nil queue:nil usingBlock:^(NSNotification *n) {
    if (token) {
      [NSNotificationCenter.defaultCenter removeObserver:token];
      token = nil;
      Start(fd, support);
    }
  }];
}
