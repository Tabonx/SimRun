// target.m — in the app a UI test tests (daemon.m starts it): what XCTest's own library, XCTAutomationSupport, does in the
// app (it evaluates the queries, and knows when the app is idle), and what SpringBoard and backboardd would do to it:
// touches and keys, through app.dylib's input modules, its scene, and URLs.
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

static void (*SetRequestingClient)(int client);   // AXRuntime's

static id gSession;       // XCTAutomationSession
static SRPeer *gRunner;

static NSDictionary *Answer(id value, NSError *error) {
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  d[@"value"] = value;
  d[@"error"] = value ? nil : error ?: [NSError errorWithDomain:@"SimRun" code:2 userInfo:@{ NSLocalizedDescriptionKey: @"the app gave no answer" }];
  return d;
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
// From the scene's coordinates to the upright screen's.
static CGAffineTransform SceneOnScreen(void) {
  CGSize screen = UIScreen.mainScreen.fixedCoordinateSpace.bounds.size;
  switch (MainScene().interfaceOrientation) {
    case UIInterfaceOrientationPortraitUpsideDown:
      return CGAffineTransformMake(-1, 0, 0, -1, screen.width, screen.height);
    case UIInterfaceOrientationLandscapeRight:
      return CGAffineTransformMake(0, 1, -1, 0, screen.width, 0);
    case UIInterfaceOrientationLandscapeLeft:
      return CGAffineTransformMake(0, -1, 1, 0, 0, screen.height);
    default:
      return CGAffineTransformIdentity;
  }
}
// { X, Y } or { X, Y, Width, Height }
static NSDictionary *Upright(NSDictionary *place) {
  CGPoint point;
  if (!place[@"Width"] && CGPointMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)place, &point)) {
    return CFBridgingRelease(CGPointCreateDictionaryRepresentation(CGPointApplyAffineTransform(point, SceneOnScreen())));
  }
  CGRect rect = CGRectNull;
  CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)place, &rect);
  return CFBridgingRelease(CGRectCreateDictionaryRepresentation(CGRectApplyAffineTransform(rect, SceneOnScreen())));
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

// UIKit hands touches to the app as it draws a frame, not as they come in: `done` is called a few frames later, or the
// app would look idle with the last ones still waiting.
@interface SRFrames : NSObject
@property int left;
@property(copy) dispatch_block_t done;
@end
@implementation SRFrames
- (void)frame:(CADisplayLink *)link {
  if (--self.left == 0) {
    [link invalidate];
    self.done();
  }
}
@end
static void AfterTouches(dispatch_block_t done) {
  SRFrames *frames = [SRFrames new];
  frames.left = 3;
  frames.done = done;
  [[CADisplayLink displayLinkWithTarget:frames selector:@selector(frame:)] addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

// Plays { offset, finger, phase, x, y }, { offset, text }, { offset, modifiers }
// and { offset, key, modifiers } events at their times.
static void Play(NSArray<NSDictionary *> *events, NSUInteger i, dispatch_time_t start, dispatch_block_t done) {
  if (i == events.count) {
    AfterKeys(^{
      AfterTouches(done);
    });
    return;
  }
  NSDictionary *e = events[i];
  dispatch_after(dispatch_time(start, (int64_t)([e[@"offset"] doubleValue] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if (e[@"phase"]) {
      CGPoint at = CGPointApplyAffineTransform(CGPointMake([e[@"x"] doubleValue], [e[@"y"] doubleValue]), CGAffineTransformInvert(SceneOnScreen()));
      TouchFinger([e[@"finger"] intValue], [e[@"phase"] intValue], at.x, at.y);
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

// ---------------------------------------------------------------- what SpringBoard does to it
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

// ---------------------------------------------------------------- the runner's requests
static void Serve(NSDictionary *q, SRReply reply) {
  NSString *op = q[@"op"];
  if ([op isEqual:@"matches"]) {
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
    SRSetScene([q[@"foreground"] boolValue], 0);
    WhenSettled(reply, @{});
  } else if ([op isEqual:@"orientation"]) {
    reply(Answer(@(MainScene().interfaceOrientation), nil));
  } else if ([op isEqual:@"upright"]) {
    reply(Answer(Upright(q[@"place"]), nil));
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
  if (!dlopen(support.fileSystemRepresentation, RTLD_NOW)) {
    LOG("%s", dlerror());
    return;
  }
  TouchFinger = dlsym(RTLD_DEFAULT, "SRHIDTouchFinger");
  KeyUsage = dlsym(RTLD_DEFAULT, "SRHIDKeyUsage");
  AfterKeys = dlsym(RTLD_DEFAULT, "SRHIDAfterKeys");
  TextInsert = dlsym(RTLD_DEFAULT, "SRTextInsert");
  SetRequestingClient = dlsym(RTLD_DEFAULT, "_AXSetRequestingClient");
  id local = [[NSClassFromString(@"XCTAccessibilityFramework") alloc] initForLocalAccess];
  gSession = [[NSClassFromString(@"XCTAutomationSession") alloc] initWithAccessibilityFramework:local];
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
  __block id token = [NSNotificationCenter.defaultCenter addObserverForName:@"UIApplicationDidBecomeActiveNotification" object:nil queue:nil usingBlock:^(NSNotification *n) {
    if (token) {
      [NSNotificationCenter.defaultCenter removeObserver:token];
      token = nil;
      Start(fd, support);
    }
  }];
}
