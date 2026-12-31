// target.m — in the app a UI test tests (daemon.m starts it): what XCTest's own library, XCTAutomationSupport, does in the
// app (it evaluates the queries, and knows when the app is idle), and what SpringBoard and backboardd would do to it:
// touches and keys, through app.dylib's input modules, its scene, and URLs.
#import "xctest.h"
#import "../../common/hook.h"
#import "spi.h"
#import "peer.h"
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <objc/runtime.h>

// app.dylib's (hid.h, textinput.h)
static void (*TouchFinger)(int finger, int phase, float x, float y);
static void (*KeyUsage)(uint32_t usage, bool down);
static void (*AfterKeys)(dispatch_block_t);
static double (*SinceTouch)(void);
static bool (*TextInsert)(NSString *);

static void (*SetRequestingClient)(int client);   // AXRuntime's

static id gSession;       // XCTAutomationSession
static SRPeer *gRunner;

static NSDictionary *Answer(id value, NSError *error) {
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  d[@"value"] = value;
  d[@"error"] = value ? nil : error ?: [NSError errorWithDomain:@"SkyRoom" code:2 userInfo:@{ NSLocalizedDescriptionKey: @"the app gave no answer" }];
  return d;
}
static NSDictionary *Done(NSString *problem) {
  return problem ? Answer(nil, [NSError errorWithDomain:@"SkyRoom" code:4 userInfo:@{ NSLocalizedDescriptionKey: problem }]) : @{};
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
    case 0x7F:   // XCUIKeyboardKey.delete
      return 0x2A;
    case '\r':
    case '\n':
      return 0x28;
    case '\t':
      return 0x2B;
    case 0x1B:
      return 0x29;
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

// UIKit handles a lift on a later turn of the run loop and presents an alert after that, and the keyboard puts a tapped
// key's letter in from a queue of its own, with an idle main thread meanwhile. One step of that may start the next only
// later, so it has to stay quiet. A touch that never ends holds it up for `turns` only, but a letter that isn't there yet for as
// long as it takes: XCTest fails the event itself after 30 s.
static void AfterKeyboard(int turns, int quiet, dispatch_block_t then) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    BOOL touching = NO;
    UIApplication *app = UIApplication.sharedApplication;
    id keyboard = [NSClassFromString(@"UIKeyboardImpl") activeInstance];
    UIWindow *window = [keyboard window];   // in a scene of its own, which has its own touches
    for (UIEvent *event in [NSSet setWithObjects:[app _touchesEvent], window ? [app _touchesEventForWindow:window] : nil, nil]) {
      for (UITouch *t in event.allTouches) {
        touching |= t.phase != UITouchPhaseEnded && t.phase != UITouchPhaseCancelled;
      }
    }
    BOOL typing = keyboard && ![[keyboard taskQueue] isEmpty];
    int left = typing || touching ? 3 : quiet - 1;
    if (typing || (turns > 0 && left > 0)) {
      AfterKeyboard(turns - !typing, left, then);
      return;
    }
    then();
  });
}

// Plays { offset, finger, phase, x, y }, { offset, text }, { offset, modifiers }
// and { offset, key, modifiers } events at their times.
static void Play(NSArray<NSDictionary *> *events, NSUInteger i, dispatch_time_t start, dispatch_block_t done) {
  if (i == events.count) {
    AfterKeys(^{
      AfterKeyboard(200, 3, done);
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
// app.dylib's (system/, settings/). It suspends an app in the background once no script runs in it, and the tests do.
void SRSystem(NSString *name, NSDictionary *args, SRReply reply) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    void (*started)(void) = dlsym(RTLD_DEFAULT, "SRLifecycleScriptStarted");
    started();
  });
  void (*perform)(NSString *, NSDictionary *, void (^)(id, NSString *)) = dlsym(RTLD_DEFAULT, "SRSystemPerform");
  perform(name, args, ^(id value, NSString *problem) {
    reply(problem || !value ? Done(problem) : Answer(value, nil));
  });
}
static NSData *Packed(NSDictionary *message) {
  return [NSKeyedArchiver archivedDataWithRootObject:message requiringSecureCoding:NO error:NULL];
}
static NSDictionary *Unpacked(NSData *data) {
  NSKeyedUnarchiver *u = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:NULL];
  u.requiresSecureCoding = NO;
  return [u decodeObjectForKey:NSKeyedArchiveRootObjectKey];
}
static void AskSpringBoard(NSDictionary *request, SRReply reply) {
  SRSystem(@"springboard", @{ @"operation": @"xctest", @"request": Packed(request) }, ^(NSDictionary *answer) {
    reply(answer[@"value"] ? Unpacked(answer[@"value"]) : answer);
  });
}
// The device's settings (settings/). UIKit takes a scene's new ones on the main thread, after FrontBoard's queue has
// passed them on.
static void Set(NSDictionary *settings, SRReply reply) {
  NSString *(*change)(NSDictionary *) = dlsym(RTLD_DEFAULT, "SRSettingsChange");
  NSString *problem = change(settings);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    reply(Done(problem));
  });
}

// ---------------------------------------------------------------- the runner's requests
static void Serve(NSDictionary *q, SRReply reply) {
  NSString *op = q[@"op"];
  if (q[@"springboard"]) {
    NSMutableDictionary *own = [q mutableCopy];
    own[@"springboard"] = nil;
    AskSpringBoard(own, reply);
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
    Play(q[@"events"], 0, dispatch_time(DISPATCH_TIME_NOW, 0), ^{
      reply(@{});
    });
  } else if ([op isEqual:@"handled"]) {
    AfterKeys(^{
      AfterKeyboard(200, 3, ^{   // a button of an alert acts once it has shown for 150 ms that it was tapped
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, MAX(0.25 - SinceTouch(), 0) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
          reply(@{});
        });
      });
    });
  } else if ([op isEqual:@"system"]) {
    SRSystem(q[@"name"], q[@"args"] ?: @{}, reply);
  } else if ([op isEqual:@"orientation"]) {
    reply(Answer(@(MainScene().interfaceOrientation), nil));
  } else if ([op isEqual:@"upright"]) {
    reply(Answer(Upright(q[@"place"]), nil));
  } else if ([op isEqual:@"set"]) {
    Set(q[@"settings"], reply);
  } else {
    reply(Answer(nil, [NSError errorWithDomain:@"SkyRoom" code:3 userInfo:@{ NSLocalizedDescriptionKey: [@"unknown request " stringByAppendingString:op] }]));
  }
}

static void Broadcast(int notification, int pid, CFTypeRef a, CFTypeRef b, int c) {
  if (notification == 1006) {   // kAXAlertNotification
    [gRunner send:@{ @"op": @"state", @"alert": @YES } reply:^(NSDictionary *r) {}];
  }
}
static void Tell(NSNotificationName name, NSDictionary *(^message)(NSNotification *)) {
  [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) {
    [gRunner send:message(n) reply:^(NSDictionary *r) {}];
  }];
}

// UIKit loads the accessibility of every framework in the process once the app runs. Until then queries miss elements,
// and a touch can fall into a main thread that is busy loading.
static void AfterAccessibility(dispatch_block_t then) {
  id loader = [NSClassFromString(@"AXCodeLoader") defaultLoader];
  if (![loader respondsToSelector:@selector(isInitialLoadFinished)] || [loader isInitialLoadFinished]) {
    then();
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    AfterAccessibility(then);
  });
}

static BOOL Load(NSString *support) {
  if (!dlopen(support.fileSystemRepresentation, RTLD_NOW)) {
    LOG("%s", dlerror());
    return NO;
  }
  SetRequestingClient = dlsym(RTLD_DEFAULT, "_AXSetRequestingClient");
  AfterKeys = dlsym(RTLD_DEFAULT, "SRHIDAfterKeys");
  SinceTouch = dlsym(RTLD_DEFAULT, "SRHIDSinceTouch");
  id local = [[NSClassFromString(@"XCTAccessibilityFramework") alloc] initForLocalAccess];
  gSession = [[NSClassFromString(@"XCTAutomationSession") alloc] initWithAccessibilityFramework:local];
  return YES;
}
static void Start(int fd, NSString *support) {
  if (!Load(support)) {
    return;
  }
  TouchFinger = dlsym(RTLD_DEFAULT, "SRHIDTouchFinger");
  KeyUsage = dlsym(RTLD_DEFAULT, "SRHIDKeyUsage");
  TextInsert = dlsym(RTLD_DEFAULT, "SRTextInsert");
  void (*tellBroadcasts)(void (*)(int, int, CFTypeRef, CFTypeRef, int)) = dlsym(RTLD_DEFAULT, "_AXUIElementRegisterNotificationBypassCallback");
  tellBroadcasts(Broadcast);
  gRunner = [[SRPeer alloc] initWithSocket:fd handler:^(NSDictionary *request, SRReply reply) {
    dispatch_async(dispatch_get_main_queue(), ^{   // UIKit's thread, and XCTAutomationSupport's
      SetRequestingClient(2);   // XCTest: others aren't told every accessibility identifier
      Serve(request, reply);
    });
  } closed:^{
    exit(0);
  }];
  Tell(UIApplicationDidEnterBackgroundNotification, ^NSDictionary *(NSNotification *n) {
    return @{ @"op": @"state", @"foreground": @NO };
  });
  Tell(UIApplicationDidBecomeActiveNotification, ^NSDictionary *(NSNotification *n) {
    return @{ @"op": @"state", @"foreground": @YES };
  });
  Tell(@"SRSpringBoardProcess", ^NSDictionary *(NSNotification *n) {   // springboard/
    return @{ @"op": @"state", @"springboard": n.object };
  });
  AfterAccessibility(^{
    [gRunner send:@{ @"op": @"ready", @"foreground": @YES } reply:^(NSDictionary *r) {}];
  });
}

// In the app's SpringBoard, whose requests come through the app.
static void StartInSpringBoard(NSString *support) {
  void (*on)(NSString *, void (^)(NSDictionary *, void (^)(id, NSString *))) = dlsym(RTLD_DEFAULT, "SRSystemOn");
  on(@"xctest", ^(NSDictionary *args, void (^reply)(id, NSString *)) {
    AfterAccessibility(^{
      SetRequestingClient(2);
      Serve(Unpacked(args[@"request"]), ^(NSDictionary *answer) {
        reply(Packed(answer), nil);
      });
    });
  });
  [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    Load(support);
  }];
}

// SwiftUI names its tabs when accessibility is first used. UIKit.axbundle hands a label that comes this late on to the
// tab's button, but no identifier: in the Simulator bundles are still loading then, and the last one makes up for it.
static void NameTabButtons(void) {
  Method method = SRMethod(NSClassFromString(@"UITab"), @selector(setAccessibilityIdentifier:), "v@:@");
  if (!method) {
    return;
  }
  void (*set)(id, SEL, NSString *) = (void *)method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^(id tab, NSString *identifier) {
    set(tab, @selector(setAccessibilityIdentifier:), identifier);
    [[[tab valueForKey:@"_linkedTabBarItem"] valueForKey:@"view"] setAccessibilityIdentifier:identifier];
  }));
}

// The socket to the runner is this process's standard input.
__attribute__((constructor)) static void SRXCTestTargetStart(void) {
  const char *path = getenv("SKYROOM_AUTOMATION_SUPPORT");
  if (!path) {
    return;
  }
  NSString *support = @(path);
  if ([NSBundle.mainBundle.bundleIdentifier isEqual:@"com.apple.springboard"]) {
    StartInSpringBoard(support);
    return;
  }
  NameTabButtons();
  int fd = fcntl(0, F_DUPFD_CLOEXEC, 3), null = open("/dev/null", O_RDONLY);
  dup2(null, 0);
  close(null);
  BOOL (*installAtOnce)(void) = dlsym(RTLD_DEFAULT, "SRAXInstallCategoriesAtOnce");
  if (!installAtOnce()) {
    LOG("this runtime's accessibility may be late");
  }
  __block id token = [NSNotificationCenter.defaultCenter addObserverForName:@"UIApplicationDidBecomeActiveNotification" object:nil queue:nil usingBlock:^(NSNotification *n) {
    if (token) {
      [NSNotificationCenter.defaultCenter removeObserver:token];
      token = nil;
      Start(fd, support);
    }
  }];
}
