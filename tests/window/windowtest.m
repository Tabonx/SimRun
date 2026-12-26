// windowtest.m — a run's window without showing it: who may use the app through it, what tells runs apart, and what Copy for Agent
// leaves out, and which SimRun its menus open. `windowtest draw <dir>` draws it in its states, light and dark.
#import <Cocoa/Cocoa.h>
#import "crash/foragent.h"
#import "hub/hub.h"
#import "interface/installed.h"
#import "running/running.h"
#import "server/server.h"
#import "session/mirrorwindow.h"
#import "session/session.h"
#import "session/stateview.h"
#import <objc/runtime.h>

static int failures;
static void Expect(BOOL ok, NSString *what) {
  if (!ok) {
    printf("FAIL %s\n", what.UTF8String);
    failures++;
  }
}
static void WaitFor(BOOL (^there)(void)) {
  NSDate *late = [NSDate dateWithTimeIntervalSinceNow:10];
  while (!there() && late.timeIntervalSinceNow > 0) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
  }
}

// ---------------------------------------------------------------- the app's end of it
static mach_port_t gApp;
static SRSession *Session(BOOL personal) {
  SRSession *s = [[SRSession alloc] initWithTitle:@"Showcase" screenSize:NSMakeSize(402, 874) cornerRadius:55];
  s.personal = personal;
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &gApp);
  sr_port_msg_t hello = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0) | MACH_MSGH_BITS_COMPLEX, .msgh_size = sizeof hello,
                                 .msgh_remote_port = [[s valueForKey:@"_port"] unsignedIntValue], .msgh_id = SR_MSG_HELLO },
                          .b = { 1 }, .port = { .name = gApp, .disposition = MACH_MSG_TYPE_MAKE_SEND, .type = MACH_MSG_PORT_DESCRIPTOR } };
  Expect(mach_msg(&hello.h, MACH_SEND_MSG, sizeof hello, 0, 0, 0, 0) == KERN_SUCCESS, @"hello");
  WaitFor(^BOOL {
    return [[s valueForKeyPath:@"_view.inputPort"] unsignedIntValue] != 0;
  });
  [s setValue:@YES forKey:@"windowOpen"];
  [s performSelector:@selector(noteControl)];
  return s;
}
// What it was sent since the last call: "down 3", "up", "key 0 down"…
static NSString *Got(void) {
  union {
    sr_input_msg_t in;
    char buf[2048];
  } m;
  NSMutableArray *got = [NSMutableArray array];
  while (mach_msg(&m.in.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof m, gApp, 0, 0) == KERN_SUCCESS) {
    [got addObject:m.in.h.msgh_id != SR_MSG_INPUT ? @"text" : m.in.kind == SR_IN_TOUCH_BEGAN ? @"touch" : m.in.kind == SR_IN_TOUCH_ENDED ? @"lift"
                   : m.in.kind == SR_IN_KEY_DOWN ? [NSString stringWithFormat:@"press %d", m.in.keycode] : m.in.kind == SR_IN_KEY_UP ? [NSString stringWithFormat:@"release %d", m.in.keycode] 
                   : m.in.kind == SR_IN_SCROLL ? [NSString stringWithFormat:@"scroll %d", ((sr_scroll_payload_t *)m.in.text)->phase]
                   : m.in.kind == SR_IN_GESTURE ? [NSString stringWithFormat:@"gesture %d %d", ((sr_gesture_payload_t *)m.in.text)->type, ((sr_gesture_payload_t *)m.in.text)->phase] : @"other"];
  }
  return [got componentsJoinedByString:@", "];
}
static NSEvent *Mouse(NSEventType type) {
  return [NSEvent mouseEventWithType:type location:NSMakePoint(100, 100) modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:1];
}
static NSEvent *Key(NSEventType type, NSString *characters, unsigned short code, NSEventModifierFlags flags) {
  return [NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:flags timestamp:0 windowNumber:0 context:nil characters:characters
       charactersIgnoringModifiers:characters isARepeat:NO keyCode:code];
}
// Fingers on the trackpad. AppKit makes no such event for others.
@interface Fingers : NSObject
@property NSEventPhase phase, momentumPhase;
@property CGFloat magnification, rotation, scrollingDeltaX, scrollingDeltaY;
@property BOOL hasPreciseScrollingDeltas;
@property NSPoint locationInWindow;
@property NSTimeInterval timestamp;
@end
@implementation Fingers
@end
static NSEvent *Trackpad(NSEventPhase phase) {
  Fingers *f = [Fingers new];
  f.phase = phase;
  return (NSEvent *)f;
}
static void Hold(SRSession *s) {
  NSView<NSTextInputClient> *view = [s valueForKey:@"_view"];
  [view mouseDown:Mouse(NSEventTypeLeftMouseDown)];
  [view keyDown:Key(NSEventTypeKeyDown, @"a", 0, 0)];
}

static void TestControl(void) {
  SRSession *s = Session(NO);
  NSView<NSTextInputClient> *view = [s valueForKey:@"_view"];
  __block int told = 0;
  id token = [NSNotificationCenter.defaultCenter addObserverForName:SRSessionControlDidChangeNotification object:s queue:nil usingBlock:^(NSNotification *n) {
    told++;
  }];
  Hold(s);
  [view insertText:@"typed" replacementRange:NSMakeRange(NSNotFound, 0)];
  [view tryToPerform:@selector(paste:) with:nil];
  Expect(!Got().length && !s.attended && !s.lastInput, @"an agent's app gets what a person does while they only look");
  sr_input_msg_t remote = { .kind = SR_IN_TOUCH_BEGAN };
  [s sendInput:&remote];
  Expect([Got() isEqual:@"touch"] && !s.inControl, @"a remote viewer's input is lost, or takes over the window");
  [s takeOver:nil];
  [view mouseUp:Mouse(NSEventTypeLeftMouseUp)];
  Expect(!Got().length && s.attended && told == 1, @"taking over lifts a touch that never began");
  Hold(s);
  Expect([Got() isEqual:@"touch, press 0"], @"after Take Over the app doesn't get input");
  [s giveBack:nil];
  Expect([Got() isEqual:@"lift, release 0"] && !s.attended && told == 2, @"Give Back leaves something held");
  Hold(s);
  Expect(!Got().length, @"input after Give Back");
  [view scrollWheel:Trackpad(NSEventPhaseBegan)];
  [s takeOver:nil];
  [view scrollWheel:Trackpad(NSEventPhaseChanged)];
  [view magnifyWithEvent:Trackpad(NSEventPhaseBegan)];
  [view rotateWithEvent:Trackpad(NSEventPhaseBegan)];
  [view rotateWithEvent:Trackpad(NSEventPhaseEnded)];
  Expect([Got() isEqual:@"scroll 4, gesture 1 1, gesture 2 1, gesture 2 8"], @"the trackpad after Take Over");
  [s giveBack:nil];
  [view scrollWheel:Trackpad(NSEventPhaseEnded)];
  [view magnifyWithEvent:Trackpad(NSEventPhaseEnded)];
  Expect([Got() isEqual:@"scroll 16, gesture 1 16"], @"Give Back leaves fingers on the screen");
  [s takeOver:nil];
  Hold(s);
  Got();
  [s closeWindow];
  Expect([Got() isEqual:@"lift, release 0"] && !s.inControl && !s.windowOpen && told == 6, @"closing the window leaves something held, or the person in control");
  [NSNotificationCenter.defaultCenter removeObserver:token];

  s = Session(YES);
  view = [s valueForKey:@"_view"];
  [s giveBack:nil];
  Hold(s);
  Expect([Got() isEqual:@"touch, press 0"], @"a person's own run isn't in their control");
  NSEventModifierFlags command = NSEventModifierFlagCommand;
  Expect([view performKeyEquivalent:Key(NSEventTypeKeyDown, @"0", 29, command)] && [Got() isEqual:@"press 29"], @"⌘0 isn't the app's");
  for (NSArray *own in @[ @[ @"q", @12, @(command) ], @[ @"r", @15, @(command) ], @[ @"s", @1, @(command | NSEventModifierFlagOption) ] ]) {
    Expect(![view performKeyEquivalent:Key(NSEventTypeKeyDown, own[0], [own[1] intValue], [own[2] unsignedIntegerValue])], [@"the app takes SimRun's ⌘" stringByAppendingString:own[0]]);
  }
}

static void TestFrame(void) {
  SRSession *s = Session(NO);
  SRMirrorWindow *w = (SRMirrorWindow *)s.window;
  [w setScreenTopLeft:NSMakePoint(300, 900)];
  NSRect screen = w.screenFrame;
  w.control = SRControlPlain;
  Expect(NSEqualRects(w.screenFrame, screen), @"the screen moves when the bar goes");
  w.control = SRControlTaken;
  Expect(NSEqualRects(w.screenFrame, screen), @"the screen moves when the bar comes");
  w.scale = 0.5;
  Expect(NSMinX(w.screenFrame) == 300 && NSMaxY(w.screenFrame) == 900 && fabs(NSWidth(w.screenFrame) - 201) < 1, @"scaling moves the screen");
}

static void TestPlaces(void) {
  NSDictionary *(^run)(NSDictionary *) = ^(NSDictionary *more) {
    NSMutableDictionary *d = [@{ @"launchID": NSUUID.UUID.UUIDString, @"bundleID": @"a.b", @"device": @"iPhone 17", @"repository": @"notes", @"branch": @"main", @"folder": @"notes", @"pid": @1 } mutableCopy];
    [d addEntriesFromDictionary:more];
    return d;
  };
  NSDictionary *one = run(@{}), *dark = run(@{ @"profile": @"dark" }), *pad = run(@{ @"device": @"iPad" }), *twin = run(@{ @"pid": @2 });
  NSMutableDictionary *withoutID = [one mutableCopy], *twinWithoutID = [twin mutableCopy];
  withoutID[@"launchID"] = twinWithoutID[@"launchID"] = nil;
  NSArray<NSArray *> *cases = @[
    @[ @"notes, main", SRRunPlace(one, @[ one, run(@{ @"bundleID": @"c.d" }), run(@{ @"branch": @"feature/x" }) ]) ],
    @[ @"notes, main · dark", SRRunPlace(dark, @[ one, dark ]) ],
    @[ @"notes, main · Default", SRRunPlace(one, @[ one, dark ]) ],
    @[ @"notes, main · Default · iPad", SRRunPlace(pad, @[ one, dark, pad ]) ],
    @[ @"notes, main · Default · pid 2", SRRunPlace(twin, @[ one, dark, twin ]) ],
    @[ @"notes, main", SRRunPlace(withoutID, @[ withoutID ]) ],
    @[ @"notes, main · Default · pid 1", SRRunPlace(withoutID, @[ withoutID, twinWithoutID ]) ],
    @[ @"notes", SRRunPlace(run(@{ @"branch": @"notes" }), @[]) ],
    @[ @"notes", SRRunPlace(@{ @"launchID": @"x", @"title": @"Notes", @"cwd": @"/nowhere/notes" }, @[]) ],
  ];
  for (NSArray *c in cases) {
    Expect([c[0] isEqual:c[1]], [NSString stringWithFormat:@"\"%@\" instead of \"%@\"", c[1], c[0]]);
  }
}

@interface SRInterface (Check)
- (NSMenu *)menu;
@end
// A disabled shortcut earlier in the main menu can swallow the inspector's key equivalent.
static void TestOverviewShortcut(void) {
  NSApp.mainMenu = [[SRInterface new] menu];
  NSWindow *window = SRHub.shared.window;
  [window.delegate windowDidBecomeMain:[NSNotification notificationWithName:NSWindowDidBecomeMainNotification object:window]];
  NSSplitViewController *split = (NSSplitViewController *)window.contentViewController;
  NSSplitViewItem *inspector = split.splitViewItems.lastObject;
  NSEvent *key = Key(NSEventTypeKeyDown, @"i", 34, NSEventModifierFlagOption | NSEventModifierFlagCommand);
  Expect(inspector.collapsed && [NSApp.mainMenu performKeyEquivalent:key] && !inspector.collapsed, @"⌥⌘I did not open the inspector");
  Expect([NSApp.mainMenu performKeyEquivalent:key] && inspector.collapsed, @"⌥⌘I did not close the inspector");
  NSCountedSet *keys = [NSCountedSet set];
  for (NSMenuItem *m in NSApp.mainMenu.itemArray) {
    for (NSMenuItem *item in m.submenu.itemArray) {
      if (item.keyEquivalent.length) {
        [keys addObject:[NSString stringWithFormat:@"%lu%@", (unsigned long)item.keyEquivalentModifierMask, item.keyEquivalent]];
      }
    }
  }
  for (NSString *key in keys) {
    Expect([keys countForObject:key] == 1, [@"Two menu items have the shortcut " stringByAppendingString:key]);
  }
  [window.delegate windowDidResignMain:[NSNotification notificationWithName:NSWindowDidResignMainNotification object:window]];
  Expect(!window.visible && !SRHub.shared.watch.watching, @"The overview must stay offscreen");
}

// A crash, then what replaces it on Relaunch: no picture, no text, no buttons.
static void TestStates(void) {
  SRSession *s = Session(YES);
  __block int pressed = 0;
  NSButton *relaunch = SRBlockButton(@"Relaunch", ^{
    pressed++;
    [s showState:[[SRStateView alloc] initWithImage:nil title:@"Starting" text:nil code:nil buttons:@[] card:YES]];
  });
  SRStateView *crash = [[SRStateView alloc] initWithImage:nil title:@"Showcase crashed" text:@"Index out of range" code:@"Feed.swift:88" buttons:@[ relaunch ] card:YES];
  Expect([crash.summary isEqual:@"Showcase crashed\nIndex out of range\nFeed.swift:88"], @"what VoiceOver says of a crash");
  [s showState:crash];
  [relaunch performClick:nil];
  Expect(pressed == 1 && !crash.superview, @"Relaunch in a crashed window");
}

// An app that crashes, is started again and crashes before it has drawn: the window it left is the later run's.
static NSButton *Button(SRSession *s, NSString *title) {
  NSMutableArray<NSView *> *views = [NSMutableArray arrayWithObject:s.stateView];
  for (NSUInteger i = 0; i < views.count; i++) {
    if ([views[i] isKindOfClass:NSButton.class] && [((NSButton *)views[i]).title isEqual:title]) {
      return (NSButton *)views[i];
    }
    [views addObjectsFromArray:views[i].subviews];
  }
  return nil;
}
@interface SRServer (Ends)
- (void)finish:(SRRequest *)r status:(int)status;
@end
static void TestCrashAgain(void) {
  SRServer *server = [SRServer new];
  SRRequest *(^run)(SRRequest *) = ^(SRRequest *before) {
    SRRequest *r = [SRRequest new];
    r.title = @"Showcase";
    r.argv = @[ @"/nowhere/Showcase" ];
    r.request = @{ @"argv": r.argv, @"env": @[], @"cwd": @"/" };
    r.replaces = before;
    return r;
  };
  SRRequest *(^crash)(SRSession *, SRRequest *) = ^(SRSession *s, SRRequest *before) {
    SRRequest *r = run(before);
    r.session = s;
    [server->_active addObject:r];
    [server finish:r status:SIGABRT];
    return r;
  };
  SRSession *window = Session(YES);
  SRRequest *first = crash(window, nil);
  Expect([server requestForWindow:window.window] == first && [window.stateView.summary hasPrefix:@"Showcase crashed"], @"a crash in its own window");
  SRRequest *second = crash([[SRSession alloc] initWithTitle:@"Showcase" screenSize:NSMakeSize(402, 874) cornerRadius:55], first);
  Expect([server requestForWindow:window.window] == second && !first.endedSession, @"the window isn't that of the run it tells of");

  [Button(window, @"Relaunch") performClick:nil];
  Expect([window.stateView.summary hasPrefix:@"Couldn’t start Showcase"] && second.endedSession == window, @"Relaunch of a run without a window of its own doesn't say why it can't");
  [second.crash setValue:@"explained" forKey:@"text"];
  for (dispatch_block_t late in [second.crash valueForKey:@"waiting"]) {
    late();
  }
  Expect([window.stateView.summary hasPrefix:@"Couldn’t start Showcase"], @"a crash report that comes late hides what came after the crash");

  SRRequest *third = run(second);
  third.problem = @"no";
  [server launch:third];
  Expect(third.session.predecessor == window, @"the third run doesn't take the window");
  [window closeWindow];

  SRSession *last = third.session;
  last.placeName = nil;
  [last setValue:@YES forKey:@"windowOpen"];
  [server finish:third status:SIGABRT];
  SRRequest *fourth = crash([[SRSession alloc] initWithTitle:@"Showcase" screenSize:NSMakeSize(402, 874) cornerRadius:55], third);
  Expect(fourth.endedSession == last && server.requestsWithWindow.count == 1, @"the fourth run hasn't got the window");
  [last closeWindow];
  WaitFor(^BOOL {
    return !fourth.endedSession;
  });
  Expect(!fourth.endedSession && !server.requestsWithWindow.count, @"a closed window is still a run's");
  [server flushRecords];
}

static void TestAgent(void) {
  NSDictionary *run = @{ @"launchID": @"ID-1", @"title": @"Showcase", @"bundleID": @"a.b", @"app": @"/x/Showcase.app", @"cwd": @"/x", @"branch": @"main", @"profile": @"dark",
                         @"device": @"iPhone 17", @"runtime": @"iOS 27.3", @"log": @"/x/s.log",
                         @"exit": @{ @"reason": @"crashed (SIGTRAP)", @"why": @"Index out of range", @"where": @"Feed.swift:88", @"report": @"/r/S.ips", @"explanation": @"SECRET" } };
  NSDictionary *request = @{ @"argv": @[ @"/x/Showcase.app", @"-mock", @"--token=SECRET", @"-key", @"SECRET", @"-with space SECRET" ], @"env": @[ @"INHERITED=SECRET", @"API=SECRET" ],
                             @"named": @[ @"API" ], @"variables": @{ @"TOKEN": @"SECRET" }, @"launch": @{ @"name": @"openurl", @"args": @{ @"url": @"app://SECRET" } } };
  NSString *text = SRCrashForAgent(run, request, @"/tmp/s.sock");
  for (NSString *has in @[ @"Index out of range", @"Feed.swift:88", @"/r/S.ips", @"/x/Showcase.app", @"branch main", @"dark", @"iPhone 17, iOS 27.3", @"-mock --token=… -key … …", @"API, TOKEN",
                           @"SIMRUND_SOCKET='/tmp/s.sock' simrun relaunch ID-1" ]) {
    Expect([text containsString:has], [@"Copy for Agent leaves out " stringByAppendingString:has]);
  }
  Expect(![text containsString:@"SECRET"] && ![text containsString:@"INHERITED"], [@"Copy for Agent tells a secret:\n" stringByAppendingString:text]);
  text = SRCrashForAgent(@{ @"title": @"bare", @"executable": @"/x/bare", @"launchID": @"ID-2", @"exit": @{ @"reason": @"crashed (SIGKILL)" } }, @{ @"argv": @[ @"/x/bare" ] }, nil);
  Expect([text containsString:@"macOS wrote none"] && ![text containsString:@"null"], [@"after a crash without a report:\n" stringByAppendingString:text]);
}

// ---------------------------------------------------------------- the interface it opens
@interface SRServer (Shows)
- (void)showAllRuns:(id)s;
- (void)showSettings:(id)s;
@end
static void TestInterface(NSString *dir) {
  NSString *published = [dir stringByAppendingPathComponent:@".local/share/simrun/current/SimRun.app"], *program = [published stringByAppendingPathComponent:@"Contents/MacOS/SimRun"];
  setenv("SIMRUN_PUBLISH_HOME", dir.UTF8String, 1);
  __block NSString *own = @"/checkout/build/SimRun.app";
  __block NSArray *opened = nil;
  __block NSDictionary *environment = nil;
  Method path = class_getInstanceMethod(NSBundle.class, @selector(bundlePath));
  Method open = class_getInstanceMethod([NSTask new].class, @selector(launchAndReturnError:));
  IMP realPath = method_setImplementation(path, imp_implementationWithBlock(^(NSBundle *b) {
    return own;
  }));
  IMP realOpen = method_setImplementation(open, imp_implementationWithBlock(^(NSTask *task, NSError **error) {
    opened = task.arguments;
    environment = task.environment;
    return YES;
  }));
  SRServer *server = [SRServer new];
  [server showAllRuns:nil];
  Expect([opened isEqual:@[ @"-n", own, @"--args" ]], @"without a published SimRun a checkout's opens itself");
  [NSFileManager.defaultManager createDirectoryAtPath:program.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [NSFileManager.defaultManager createFileAtPath:program contents:nil attributes:@{ NSFilePosixPermissions: @0755 }];
  [server showAllRuns:nil];
  Expect([opened isEqual:@[ @"-n", published, @"--args" ]], @"a checkout's run window shows all runs in the published SimRun");
  Expect(!environment[@"SIMRUND_SOCKET"] && !environment[@"SIMRUN_DATA"] && environment[@"HOME"] && environment[@"SIMRUN_PUBLISH_HOME"], @"the published SimRun isn't led to the checkout's server");
  [server showSettings:nil];
  Expect([opened isEqual:@[ @"-n", published, @"--args", @"--settings" ]], @"a checkout's run window shows the published SimRun's settings");
  Expect([SRAppToOpen(@[ @"--settings" ]) isEqual:published], @"a checkout's build opened by itself gives way to the published SimRun");
  Expect([SRAppToOpen(@[ @"--interface" ]) isEqual:own], @"a checkout's build is the interface when told to");
  own = @"/Applications/SimRun.app";
  [server showSettings:nil];
  Expect([opened isEqual:@[ @"-n", own, @"--args", @"--settings" ]], @"any other SimRun opens itself");
  method_setImplementation(path, realPath);
  method_setImplementation(open, realOpen);
}

// ---------------------------------------------------------------- pictures
static void Draw(NSString *dir) {
  NSView * (^crash)(void) = ^{
    return [[SRStateView alloc] initWithImage:[NSImage imageWithSystemSymbolName:@"xmark.octagon.fill" accessibilityDescription:nil] title:@"Showcase crashed" text:@"Fatal error: Index out of range"
                                         code:@"FeedStore.swift:88" buttons:@[ SRBlockButton(@"Relaunch", ^{}), SRBlockButton(@"Copy for Agent", ^{}), SRBlockButton(@"Report", ^{}) ] card:YES];
  };
  NSView * (^start)(void) = ^{
    return [[SRStateView alloc] initWithImage:[NSImage imageNamed:NSImageNameApplicationIcon] title:@"Starting Showcase…" text:@"It hasn’t shown anything yet." code:nil
                                      buttons:@[ SRBlockButton(@"Quit", ^{}) ] card:NO];
  };
  for (NSString *look in @[ @"light", @"dark" ]) {
    NSApp.appearance = [NSAppearance appearanceNamed:[look isEqual:@"dark"] ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    int i = 0;
    for (NSArray *c in @[ @[ @"looking", @(SRControlLooking), @1 ], @[ @"taken", @(SRControlTaken), @1 ], @[ @"plain", @(SRControlPlain), @1 ], @[ @"narrow", @(SRControlTaken), @0.45 ],
                          @[ @"crashed", @(SRControlPlain), @1, crash ], @[ @"crashed-narrow", @(SRControlPlain), @0.45, crash ], @[ @"starting", @(SRControlPlain), @1, start ] ]) {
      SRSession *s = Session(YES);
      SRMirrorWindow *w = (SRMirrorWindow *)s.window;
      [s setFrameName:@"Showcase" place:@"simrun, feature/run-window · list-dark"];
      w.control = [c[1] integerValue];
      w.scale = [c[2] doubleValue];
      if (c.count > 3) {
        [s showState:(SRStateView *)((NSView * (^)(void))c[3])()];
      }
      [w layoutIfNeeded];
      NSView *view = w.contentView;
      NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
      [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
      [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[dir stringByAppendingFormat:@"/%@-%d-%@.png", look, i++, c[0]] atomically:YES];
    }
  }
}

int main(int argc, char **argv) {
  @autoreleasepool {
    char own[] = "/tmp/simrun-windowtest-XXXXXX";
    if (!mkdtemp(own)) {
      perror(own);
      return 1;
    }
    NSString *dir = @(own);
    setenv("SIMRUND_LOG", [dir stringByAppendingString:@"/simrund.log"].UTF8String, 1);
    setenv("SIMRUND_SOCKET", [dir stringByAppendingString:@"/s.sock"].UTF8String, 1);
    setenv("SIMRUN_DATA", [dir stringByAppendingString:@"/data"].UTF8String, 1);
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    // It beeps for a key that nothing takes, on the Mac of whoever runs the checks.
    method_setImplementation(class_getInstanceMethod(NSResponder.class, @selector(noResponderFor:)), imp_implementationWithBlock(^(NSResponder *r, SEL event){}));
    if (argc == 3 && !strcmp(argv[1], "draw")) {
      Draw(@(argv[2]));
    } else {
      TestControl();
      TestFrame();
      TestPlaces();
      TestStates();
      TestCrashAgain();
      TestAgent();
      TestOverviewShortcut();
      TestInterface(dir);
    }
    [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  }
  return failures ? 1 : 0;
}
