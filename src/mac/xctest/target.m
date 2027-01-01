// target.m — in the macOS app a UI test tests (daemon.m starts it): XCTest's own library reads the app's elements and evaluates the queries,
// and mac.dylib clicks and types (docs/xctest.md).
#import "xctest.h"
#import "../../sim/shims/xctest/spi.h"
#import "../mac.h"
#include <dlfcn.h>
#include <fcntl.h>
#import <objc/runtime.h>

extern AXUIElementRef NSAccessibilityCreateAXUIElementRef(id element);

static NSError *Error(NSString *problem) {
  return [NSError errorWithDomain:@"SkyRoom" code:1 userInfo:@{ NSLocalizedDescriptionKey: problem }];
}
static NSDictionary *Answer(id value, NSError *error) {
  return value ? @{ @"value": value } : @{ @"error": error ?: Error(@"the app gave no answer") };
}

// A unit test that asks for these is told that they aren't there.
NSData *SRScreenshotOnDisplay(NSData *png, CGRect rect, double scale, NSInteger orientation) {
  return nil;
}
void SRSystem(NSString *name, NSDictionary *args, SRReply reply) {
  reply(@{ @"error": Error([NSString stringWithFormat:@"skyroom test doesn't support %@ for a macOS app", name]) });
}

// mac.dylib's (mac.h)
#define SR_MAC(function) static __typeof__(SRMac##function) *function
SR_MAC(TestElementAt);
SR_MAC(TestMove);
SR_MAC(TestPress);
SR_MAC(TestDrag);
SR_MAC(TestScroll);
SR_MAC(TestRefused);
SR_MAC(TestPicture);
SR_MAC(TestRelease);
SR_MAC(TestHold);
SR_MAC(TestKey);
SR_MAC(TestInsert);
SR_MAC(TestWhenTaken);
SR_MAC(OpenMenu);
SR_MAC(LookInto);
SR_MAC(LookAway);
SR_MAC(Choose);
#define SR_FIND(function) function = dlsym(RTLD_DEFAULT, "SRMac" #function)

// ---------------------------------------------------------------- menus
// The app's menu bar has no place on any display, so its items get one where the bar would be. A menu of it opens only for the test, and so
// does a submenu of any open menu: their items are performed without (docs/macos.md).
static NSMenu *gOpen;
static NSRect (*gFrame)(id, SEL);   // -[NSMenuItem accessibilityFrame]

static NSMenu *Top(void) {
  return OpenMenu() ?: NSApp.mainMenu;
}
static NSMenu *Deepest(void) {
  for (NSMenu *menu = gOpen; menu; menu = menu.supermenu) {
    if (menu == Top()) {
      return gOpen;
    }
  }
  return Top();
}
static BOOL IsOpen(NSMenu *menu) {
  for (NSMenu *open = Deepest(); open; open = open.supermenu) {
    if (open == menu) {
      return YES;
    }
  }
  return NO;
}
// An alternate takes the place of the item before it while the keys that only it has are held.
static NSArray<NSMenuItem *> *Shown(NSMenu *menu) {
  NSMutableArray<NSMenuItem *> *shown = [NSMutableArray array];
  NSMenuItem *before = nil;
  for (NSMenuItem *item in menu.itemArray) {
    if (!item.alternate) {
      before = item;
    }
    NSEventModifierFlags held = NSEvent.modifierFlags, only = item.keyEquivalentModifierMask & ~before.keyEquivalentModifierMask;
    if (item.hidden || (item.alternate && (!held || held != only))) {
      continue;
    }
    if (item.alternate) {
      [shown removeObjectIdenticalTo:before];
    }
    [shown addObject:item];
  }
  return shown;
}
static CGRect Turned(CGRect r) {   // between the upper and the lower left corner of the first display
  r.origin.y = NSMaxY(NSScreen.screens.firstObject.frame) - CGRectGetMaxY(r);
  return r;
}
// From the upper left corner; CGRectNull: it isn't seen.
static CGRect PlaceOf(NSMenuItem *item) {
  NSArray *all = Shown(item.menu);
  NSUInteger i = [all indexOfObjectIdenticalTo:item];
  if (!IsOpen(item.menu) || i == NSNotFound) {
    return CGRectNull;
  }
  CGSize display = NSScreen.screens.firstObject.frame.size;
  if (item.menu == NSApp.mainMenu) {
    CGFloat width = MIN(80, display.width / all.count);
    return CGRectMake(i * width, 0, width, 24);
  }
  if (item.menu == Top()) {
    return Turned(gFrame(item, @selector(accessibilityFrame)));
  }
  NSMenu *above = item.menu.supermenu;
  CGRect owner = PlaceOf(above.itemArray[[above indexOfItemWithSubmenu:item.menu]]);
  BOOL below = above == NSApp.mainMenu;
  CGFloat height = MIN(22, (display.height - 24) / all.count), x = below ? owner.origin.x : CGRectGetMaxX(owner), width = 200;
  CGFloat y = below ? 24 : MIN(owner.origin.y, display.height - height * all.count);
  return CGRectMake(x + width > display.width ? owner.origin.x - width : x, y + i * height, width, height);
}
static NSMenuItem *ItemUnder(CGPoint p) {
  for (NSMenu *menu = Deepest(); menu; menu = menu.supermenu) {
    for (NSMenuItem *item in Shown(menu)) {
      if (CGRectContainsPoint(PlaceOf(item), p)) {
        return item;
      }
    }
  }
  return nil;
}
static void Open(NSMenu *menu) {   // nil: only closes those that are
  NSMenu *before = gOpen;
  BOOL opens = menu && !IsOpen(menu);
  gOpen = menu;
  for (; before && !IsOpen(before); before = before.supermenu) {
    LookAway(before);
  }
  if (opens) {
    LookInto(menu);
  }
}
static void PlaceMenus(void) {
  Method frame = class_getInstanceMethod(NSMenuItem.class, @selector(accessibilityFrame)), selected = class_getInstanceMethod(NSMenuItem.class, @selector(isAccessibilitySelected));
  gFrame = (void *)method_getImplementation(frame);
  BOOL (*isSelected)(id, SEL) = (void *)method_getImplementation(selected);
  class_replaceMethod(NSMenuItem.class, @selector(accessibilityFrame), imp_implementationWithBlock(^NSRect(NSMenuItem *item) {
    CGRect place = PlaceOf(item);
    return CGRectIsNull(place) ? gFrame(item, @selector(accessibilityFrame)) : Turned(place);
  }), method_getTypeEncoding(frame));
  class_replaceMethod(NSMenuItem.class, @selector(isAccessibilitySelected), imp_implementationWithBlock(^BOOL(NSMenuItem *item) {
    return (item.submenu && IsOpen(item.submenu)) || isSelected(item, @selector(isAccessibilitySelected));
  }), method_getTypeEncoding(selected));
}

// A web page is another process's, which answers nobody that macOS hasn't allowed to control the Mac. For one element that XCTest gets no
// answer about, it finds none at all.
static void LeaveOutWebPages(void) {
  Class view = NSClassFromString(@"WKWebView");
  SEL attribute = @selector(accessibilityAttributeValue:);
  Method method = class_getInstanceMethod(view, attribute);
  if (!method) {
    return;
  }
  id (*value)(id, SEL, NSString *) = (void *)method_getImplementation(method);
  class_replaceMethod(view, attribute, imp_implementationWithBlock(^id(id web, NSString *name) {
    BOOL children = [@[ NSAccessibilityChildrenAttribute, NSAccessibilityVisibleChildrenAttribute, @"AXChildrenInNavigationOrder" ] containsObject:name];
    return children ? @[] : [name isEqual:NSAccessibilityValueAttribute] ? @"a web page, which isn't read in macOS apps so far" : value(web, attribute, name);
  }), method_getTypeEncoding(method));
  for (NSString *name in @[ @"accessibilityHitTest:", @"accessibilityFocusedUIElement" ]) {
    Method itself = class_getInstanceMethod(view, NSSelectorFromString(name));
    class_replaceMethod(view, NSSelectorFromString(name), imp_implementationWithBlock(^id(id web) {
      return web;
    }), method_getTypeEncoding(itself));
  }
}

static id ElementAt(CGPoint p) {
  id element = ItemUnder(p) ?: TestElementAt(p);
  AXUIElementRef ref = element ? NSAccessibilityCreateAXUIElementRef(element) : NULL;
  return ref ? [NSClassFromString(@"XCAccessibilityElement") elementWithAXUIElement:CFBridgingRelease(ref)] : nil;
}

// ---------------------------------------------------------------- input
static NSString *Press(CGPoint p, BOOL right, NSUInteger clicks) {
  NSMenuItem *item = ItemUnder(p);
  if (item && (!item.enabled || item.separatorItem)) {
    return nil;   // the menu stays open, as on any Mac
  }
  if (item && !item.submenu) {
    Open(nil);
    Choose(item);
  } else if (item && !(item.menu == NSApp.mainMenu && IsOpen(item.submenu))) {
    Open(item.submenu);
  } else if (Deepest() != NSApp.mainMenu) {   // the click only closes the menu
    Open(nil);
    [OpenMenu() cancelTracking];
  } else if (!TestPress(p, right, clicks)) {
    return [NSString stringWithFormat:@"no window of the app is at (%g, %g)", p.x, p.y];
  }
  return nil;
}
static NSString *InMenu(void) {
  return Deepest() == NSApp.mainMenu ? nil : @"a menu is open, and skyroom test can only click and move over its items in a macOS app";
}
static NSString *Hover(CGPoint p) {
  NSMenuItem *item = ItemUnder(p);
  if (item && InMenu()) {
    Open(item.enabled && item.submenu ? item.submenu : item.menu);
  } else if (InMenu()) {
    return InMenu();
  } else if (!item) {
    TestMove(p);
  }
  return nil;
}
static NSString *Type(NSString *character, BOOL isText) {
  if (Deepest() == Top()) {
    unichar first = [character characterAtIndex:0];
    BOOL names = first >= 0xF700 && first <= 0xF8FF;   // a key, as XCUIKeyboardKey does
    if (TestKey(character) || (isText && !names && TestInsert(character))) {
      return nil;
    }
    NSString *what = names ? [NSString stringWithFormat:@"U+%04X", first] : character;
    return [NSString stringWithFormat:isText && !names ? @"nothing takes \"%@\": it is on no key, and no text has the focus" : @"skyroom test has no key \"%@\" in a macOS app", what];
  }
  if (![character isEqual:@"\e"]) {
    return @"skyroom test can't use the keyboard in an open menu of a macOS app, except for Escape";
  }
  Open(nil);
  return nil;
}
static NSArray<NSString *> *Characters(NSString *text) {
  NSMutableArray *characters = [NSMutableArray array];
  [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences
                        usingBlock:^(NSString *c, NSRange r, NSRange around, BOOL *stop) {
                          [characters addObject:c];
                        }];
  return characters;
}
static NSEventModifierFlags Modifiers(NSUInteger flags) {   // XCUIElement.KeyModifierFlags
  return (flags & 1 << 1 ? NSEventModifierFlagShift : 0) | (flags & 1 << 2 ? NSEventModifierFlagControl : 0) | (flags & 1 << 3 ? NSEventModifierFlagOption : 0) |
         (flags & 1 << 4 ? NSEventModifierFlagCommand : 0);
}

static SRReply gPlaying;   // until all events are taken
static SRPeer *gRunner;
// What a click did may be to quit the app.
static void Quits(void) {
  if (gPlaying) {
    gPlaying(@{});
  }
  [gRunner flush];
}

// Each once the app has taken the one before.
static void Play(NSArray<NSDictionary *> *events, SRReply reply) {
  NSDictionary *e = events.firstObject;
  if (!e) {
    NSString *refused = TestRefused();
    reply(refused ? Answer(nil, SRRefusal(refused)) : @{});
    return;
  }
  NSMutableArray *rest = [[events subarrayWithRange:NSMakeRange(1, events.count - 1)] mutableCopy];
  CGPoint p = CGPointMake([e[@"x"] doubleValue], [e[@"y"] doubleValue]);
  NSString *kind = e[@"kind"], *problem = nil;
  NSEventModifierFlags after = NSEvent.modifierFlags;
  if ([kind isEqual:@"press"]) {
    problem = Press(p, [e[@"right"] boolValue], [e[@"clicks"] unsignedIntegerValue]);
  } else if ([kind isEqual:@"release"]) {
    TestRelease();
  } else if ([kind isEqual:@"hover"]) {
    problem = Hover(p);
  } else if ([kind isEqual:@"drag"]) {
    problem = InMenu() ?: TestDrag(p) ? nil : @"skyroom test can't drag from the menu bar of a macOS app";
  } else if ([kind isEqual:@"scroll"]) {
    problem = InMenu() ?: TestScroll(p, [e[@"dx"] intValue], [e[@"dy"] intValue], [e[@"phase"] intValue]) ? nil : [NSString stringWithFormat:@"no window of the app is at (%g, %g)", p.x, p.y];
  } else if ([kind isEqual:@"hold"]) {
    after = Modifiers([e[@"modifiers"] unsignedIntegerValue]);
    TestHold(after);
  } else if ([kind isEqual:@"key"]) {
    TestHold(Modifiers([e[@"modifiers"] unsignedIntegerValue]));
    problem = Type(e[@"key"], NO);
  } else {
    NSArray *characters = Characters(e[@"text"]);
    problem = characters.count ? Type(characters[0], YES) : nil;
    if (characters.count > 1) {
      [rest insertObject:@{ @"kind": @"text", @"text": [e[@"text"] substringFromIndex:[characters[0] length]] } atIndex:0];
    }
  }
  if (problem) {
    TestRelease();
    TestHold(after);
    reply(Answer(nil, Error(problem)));
    return;
  }
  CFRunLoopTimerRef held = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + [e[@"for"] doubleValue], 0, 0, 0, ^(CFRunLoopTimerRef timer) {
    TestWhenTaken(^{
      TestHold(after);
      Play(rest, reply);
    });
  });
  CFRunLoopAddTimer(CFRunLoopGetMain(), held, kCFRunLoopCommonModes);
  CFRelease(held);
}

static void WhenMenuOpens(int tries, SRReply reply) {
  if (Deepest() != NSApp.mainMenu) {
    reply(@{});
    return;
  }
  if (!tries) {
    reply(Answer(nil, Error(@"no menu has opened")));
    return;
  }
  CFRunLoopTimerRef later = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + 0.02, 0, 0, 0, ^(CFRunLoopTimerRef timer) {
    WhenMenuOpens(tries - 1, reply);
  });
  CFRunLoopAddTimer(CFRunLoopGetMain(), later, kCFRunLoopCommonModes);
  CFRelease(later);
}

// ---------------------------------------------------------------- the runner's requests
static id gSession;   // XCTAutomationSession

static void Serve(NSDictionary *q, SRReply reply) {
  NSString *op = q[@"op"];
  NSError *error = nil;
  if ([op isEqual:@"matches"]) {
    [gSession fetchMatchesForQuery:q[@"query"] reply:^(id results, NSError *e) {
      reply(Answer(results, e));
    }];
  } else if ([op isEqual:@"snapshot"]) {
    id snapshot = [gSession snapshotForElement:q[@"element"] attributes:q[@"attributes"] parameters:q[@"parameters"] timeoutControls:nil error:&error];
    reply(Answer(snapshot, error));
  } else if ([op isEqual:@"attributes"]) {
    id values = [gSession attributesForElement:q[@"element"] attributes:q[@"attributes"] error:&error];
    reply(Answer(values, error));
  } else if ([op isEqual:@"parameterized"]) {
    id value = [gSession parameterizedAttribute:q[@"attribute"] forElement:q[@"element"] parameter:q[@"parameter"] error:&error];
    reply(Answer(value, error));
  } else if ([op isEqual:@"idle"]) {
    [gSession notifyWhenMainRunLoopIsIdle:^(id value, NSError *e) {
      reply(@{});
    }];
  } else if ([op isEqual:@"animationsIdle"]) {
    [gSession notifyWhenAnimationsAreIdle:^(id value, NSError *e) {
      reply(@{});
    }];
  } else if ([op isEqual:@"at"]) {
    reply(Answer(ElementAt(CGPointMake([q[@"x"] doubleValue], [q[@"y"] doubleValue])), Error(@"nothing of the app is there")));
  } else if ([op isEqual:@"action"]) {
    AXError failed = AXUIElementPerformAction([q[@"element"] AXUIElement], (__bridge CFStringRef)q[@"action"]);
    reply(failed ? Answer(nil, Error([NSString stringWithFormat:@"the element doesn't take %@: accessibility error %d", q[@"action"], failed])) : @{});
  } else if ([op isEqual:@"picture"]) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSDictionary *picture = TestPicture([q[@"rect"] rectValue]);
      reply(picture[@"error"] ? Answer(nil, Error(picture[@"error"])) : Answer(picture, nil));
    });
  } else if ([op isEqual:@"menuOpens"]) {
    WhenMenuOpens(100, reply);
  } else if ([op isEqual:@"play"]) {
    gPlaying = reply;
    TestRefused();
    Play(q[@"events"], ^(NSDictionary *answer) {
      gPlaying = nil;
      reply(answer);
    });
  } else {
    SRSystem(q[@"name"] ?: op, nil, reply);
  }
}

static void Start(int fd, NSString *support) {
  if (!dlopen(support.fileSystemRepresentation, RTLD_NOW)) {
    LOG("%s", dlerror());
    return;
  }
  SR_FIND(TestElementAt);
  SR_FIND(TestMove);
  SR_FIND(TestPress);
  SR_FIND(TestDrag);
  SR_FIND(TestScroll);
  SR_FIND(TestRefused);
  SR_FIND(TestPicture);
  SR_FIND(TestRelease);
  SR_FIND(TestHold);
  SR_FIND(TestKey);
  SR_FIND(TestInsert);
  SR_FIND(TestWhenTaken);
  SR_FIND(OpenMenu);
  SR_FIND(LookInto);
  SR_FIND(LookAway);
  SR_FIND(Choose);
  PlaceMenus();
  LeaveOutWebPages();
  id local = [[NSClassFromString(@"XCTAccessibilityFramework") alloc] initForLocalAccess];
  gSession = [[NSClassFromString(@"XCTAutomationSession") alloc] initWithAccessibilityFramework:local];
  gRunner = [[SRPeer alloc] initWithSocket:fd handler:^(NSDictionary *request, SRReply reply) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{   // an open menu holds up the main queue
      Serve(request, reply);
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
  } closed:^{
    exit(0);
  }];
  atexit(Quits);
  [gRunner send:@{ @"op": @"ready", @"foreground": @YES } reply:^(NSDictionary *r) {}];
}

// The socket to the runner is this process's standard input.
__attribute__((constructor)) static void SRXCTestTargetStart(void) {
  const char *path = getenv("SKYROOM_AUTOMATION_SUPPORT");
  if (!path) {
    return;
  }
  NSString *support = @(path);
  int fd = fcntl(0, F_DUPFD_CLOEXEC, 3), null = open("/dev/null", O_RDONLY);
  dup2(null, 0);
  close(null);
  __block id token = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    [NSNotificationCenter.defaultCenter removeObserver:token];
    dispatch_async(dispatch_get_main_queue(), ^{
      Start(fd, support);
    });
  }];
}
