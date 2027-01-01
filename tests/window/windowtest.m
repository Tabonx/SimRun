// windowtest.m — a run's window without showing it: who may use the app through it, what tells runs apart, and what Copy for Agent
// leaves out, its inspector with all tabs, and which SkyRoom its menus open. `windowtest draw <dir>` draws it in its states, light and dark.
#import <Cocoa/Cocoa.h>
#import "apps/appdata.h"
#import "crash/foragent.h"
#import "hub/hub.h"
#import "inspector/conditionrows.h"
#import "inspector/conditions.h"
#import "inspector/data.h"
#import "inspector/inspector.h"
#import "inspector/layermirror.h"
#import "inspector/layers.h"
#import "inspector/layerscene.h"
#import "inspector/log.h"
#import "interface/installed.h"
#import "interface/interface.h"
#import "run/question.h"
#import "running/running.h"
#import "server/server.h"
#import "session/markview.h"
#import "session/mirrorwindow.h"
#import "session/screenshot.h"
#import "session/session.h"
#import "session/stateview.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include "keychain.h"
#include "skyroomd_proto.h"

static int failures;
static void Expect(BOOL ok, NSString *what) {
  if (!ok) {
    fprintf(stderr, "FAIL %s\n", what.UTF8String);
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
    Expect(![view performKeyEquivalent:Key(NSEventTypeKeyDown, own[0], [own[1] intValue], [own[2] unsignedIntegerValue])], [@"the app takes SkyRoom's ⌘" stringByAppendingString:own[0]]);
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
static void Start(SRServer *server, SRRequest *r) {
  for (SRRunState state = SRRunWaiting; state <= SRRunRunning; state++) {
    [server->_runs move:r to:state];
  }
}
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
    Start(server, r);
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
  [server->_runs move:third to:SRRunWaiting];
  [server->_runs move:third to:SRRunStarting];
  [server launch:third from:nil];
  Expect(third.session.predecessor == window, @"the third run doesn't take the window");
  [window closeWindow];

  SRSession *last = third.session;
  last.placeName = nil;
  [last setValue:@YES forKey:@"windowOpen"];
  SRRequest *fourth = crash([[SRSession alloc] initWithTitle:@"Showcase" screenSize:NSMakeSize(402, 874) cornerRadius:55], crash(last, nil));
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
  NSDictionary *request = @{ @"argv": @[ @"/x/Showcase.app", @"-mock", @"--token=SECRET", @"-key", @"SECRET", @"-with space SECRET" ], @"env": @[ @"INHERITED=SECRET" ],
                             @"variables": @{ @"TOKEN": @"SECRET", @"API": @"SECRET" }, @"launch": @{ @"name": @"openurl", @"args": @{ @"url": @"app://SECRET" } } };
  NSDictionary *conditions = @{ @"settings": @{ @"appearance": @"dark", @"operator-name": @"O'Two $HOME" }, @"location": @{ @"latitude": @-33.8688, @"longitude": @151.2093 },
                                @"privacy": @{ @"camera": @"denied", @"photos": @"not asked", @"location": @"allowed" }, @"date": [NSDate dateWithTimeIntervalSince1970:1769851800] };
  NSString *text = SRRunForAgent(run, request, conditions, @"SKYROOMD_SOCKET='/tmp/s.sock' skyroom");
  for (NSString *has in @[ @"Index out of range", @"Feed.swift:88", @"/r/S.ips", @"/x/Showcase.app", @"branch main", @"dark", @"iPhone 17, iOS 27.3", @"-mock --token=… -key … …", @"API, TOKEN",
                           @"SKYROOMD_SOCKET='/tmp/s.sock' skyroom relaunch ID-1",
                           @"skyroom set a.b -p dark appearance=dark 'operator-name=O'\\''Two $HOME'\n", @"skyroom location a.b -p dark set -33.8688,151.2093   # for all apps of this SkyRoom",
                           @"skyroom privacy a.b -p dark revoke camera   # kept in this profile", @"skyroom privacy a.b -p dark grant location   # kept, for all profiles", @"--date 2026-01-31T09:30:00Z" ]) {
    Expect([text containsString:has], [@"Copy for Agent leaves out " stringByAppendingString:has]);
  }
  Expect(![text containsString:@"photos"] && ![text containsString:@"skyroom show"], [@"Copy for Agent has a command for nothing:\n" stringByAppendingString:text]);
  Expect(![text containsString:@"SECRET"] && ![text containsString:@"INHERITED"], [@"Copy for Agent tells a secret:\n" stringByAppendingString:text]);
  text = SRRunForAgent(@{ @"title": @"bare", @"executable": @"/x/bare", @"launchID": @"ID-2", @"crashed": @YES, @"exit": @{ @"reason": @"crashed (SIGKILL)" } }, @{ @"argv": @[ @"/x/bare" ] }, @{}, @"skyroom");
  Expect([text containsString:@"macOS wrote none"] && ![text containsString:@"null"], [@"after a crash without a report:\n" stringByAppendingString:text]);
  text = SRRunForAgent(@{ @"title": @"Showcase", @"launchID": @"ID-3" }, @{ @"argv": @[ @"/x/Showcase.app" ] }, @{ @"settings": @{} }, @"skyroom");
  Expect([text containsString:@"\nskyroom show ID-3"] && ![text containsString:@"rash"] && ![text containsString:@"skyroom set"], [@"for a live run:\n" stringByAppendingString:text]);
  Expect(![text containsString:@"SOCKET"] && ![text containsString:@"another SkyRoom"], [@"for a run in the installed SkyRoom:\n" stringByAppendingString:text]);

  NSString *socket = @(getenv("SKYROOMD_SOCKET"));
  SRRequest *r = [SRRequest new];
  r.title = @"Showcase";
  r.argv = @[ @"/x/Showcase.app" ];
  unsetenv("SKYROOMD_SOCKET");
  text = [[SRServer new] describeForAgent:r];
  setenv("SKYROOMD_SOCKET", socket.UTF8String, 1);
  Expect([text containsString:@"/Library/Developer/SkyRoomDev/skyroomd.sock' skyroom relaunch "], [@"the commands for a run in SkyRoom Dev reach another SkyRoom:\n" stringByAppendingString:text]);
}

// ---------------------------------------------------------------- the inspector
static void Tell(SRSession *s, NSDictionary *what) {
  [s performSelector:@selector(appTold:) withObject:what];
}
static NSDictionary *Row(NSDictionary *conditions, NSString *name) {
  for (NSDictionary *row in SRConditionRows(conditions, @[ @"en", @"cs", @"Base" ])) {
    if ([row[@"name"] isEqual:name]) {
      return row;
    }
  }
  return nil;
}
static NSDictionary *Choice(NSDictionary *row, NSString *title) {
  for (NSDictionary *choice in row[@"choices"]) {
    if ([choice[@"title"] isEqual:title]) {
      return choice;
    }
  }
  return nil;
}
static void TestRows(void) {
  NSDictionary *settings = @{ @"appearance": @"dark", @"text-size": @"accessibility5", @"locale": @"ar_EG", @"battery-level": @"3", @"wifi-bars": @"1", @"bold-text": @"off", @"springboard": @"on" };
  NSDictionary *conditions = @{ @"settings": settings, @"location": @{ @"route": @[] }, @"next": NSNull.null, @"date": [NSDate date] };
  Expect([Choice(Row(conditions, @"Appearance"), @"Light")[@"change"] isEqual:@{ @"set": @{ @"appearance": @"default" } }], @"the default is a setting like another");
  Expect([Row(conditions, @"Text size")[@"index"] isEqual:@11], @"a text size by its other name");
  Expect([Row(conditions, @"Language")[@"value"] isEqual:[NSLocale.currentLocale localizedStringForLocaleIdentifier:@"ar_EG"]], @"a language the app doesn't have");
  Expect(![[Row(conditions, @"Language")[@"choices"] valueForKeyPath:@"change.set.locale"] containsObject:@"Base"], @"Base is offered as a language");
  Expect([Row(conditions, @"Status bar")[@"value"] isEqual:@"Wifi bars 1, 1 more"], @"a status bar that no choice makes");
  Expect([Choice(Row(conditions, @"Status bar"), @"Live")[@"change"] isEqual:(@{ @"set": @{ @"wifi-bars": @"default", @"battery-level": @"default" } })], @"Live leaves something set");
  Expect([Row(conditions, @"Accessibility")[@"changed"] boolValue] && [Row(conditions, @"Springboard")[@"changed"] boolValue], @"a setting that a command has made isn't seen");
  Expect([Row(conditions, @"Location")[@"value"] isEqual:@"On a route"], @"a route");
  Expect([Row(conditions, @"App’s date")[@"relaunch"] boolValue] && !Row(conditions, @"App’s date")[@"reset"], @"the Mac's date waits for a relaunch");
  NSDictionary *turned = @{ @"orientation": @"landscape-left" };
  Expect([Row(@{ @"settings": turned, @"stays": @"portrait" }, @"Orientation")[@"note"] isEqual:@"this app stays in portrait"], @"an app that doesn't turn isn't named");
  Expect(!Row(@{ @"settings": turned, @"stays": @"" }, @"Orientation")[@"note"] && !Row(@{ @"settings": @{}, @"stays": @"portrait" }, @"Orientation")[@"note"], @"an app that is as the device is held is said to stay");
  Expect(!Row(@{}, @"Appearance") && [Row(@{}, @"Permissions")[@"value"] isEqual:@"Not known"], @"an app that has told nothing");
  Expect([Row(@{ @"privacy": @{ @"location": @"allowed", @"location-always": @"only while in use" } }, @"Permissions")[@"value"] isEqual:@"1 allowed"], @"one permission counts twice");
  Expect([Row(@{ @"privacy": @{ @"calendar": @"write-only" } }, @"Permissions")[@"value"] isEqual:@"1 allowed"], @"a permission only to add isn't counted");
  Expect(!SRConditionStep(@"larger", settings) && !SRConditionStep(@"smaller", @{ @"text-size": @"extra-small" }), @"text beyond the last size");
  Expect([SRConditionStep(@"right", @{ @"orientation": @"landscape-left" }) isEqual:@{ @"set": @{ @"orientation": @"default" } }], @"turned back");
  Expect([SRConditionStep(@"slow", @{ @"animations": @"instant" }) isEqual:@{ @"set": @{ @"animations": @"0.1" } }]
         && [SRConditionStep(@"slow", @{ @"animations": @"0.1" }) isEqual:@{ @"set": @{ @"animations": @"default" } }], @"slow animations switch on and off");
}

static NSArray<NSString *> *Enabled(NSView *view) {
  NSMutableArray *titles = [NSMutableArray array];
  for (NSView *v in view.subviews) {
    if ([v isKindOfClass:NSControl.class] && ![v isKindOfClass:NSTextField.class] && ![v isKindOfClass:NSImageView.class] && !v.hiddenOrHasHiddenAncestor && ((NSControl *)v).enabled) {
      NSString *title = [v isKindOfClass:NSButton.class] && ![v isKindOfClass:NSPopUpButton.class] ? ((NSButton *)v).title : v.accessibilityLabel;
      [titles addObject:title.length ? title : v.accessibilityLabel ?: @"?"];
    }
    [titles addObjectsFromArray:Enabled(v)];
  }
  return titles;
}
static NSControl *Control(NSView *view, NSString *label) {
  for (NSView *v in view.subviews) {
    NSControl *found = [v isKindOfClass:NSControl.class] && [v.accessibilityLabel isEqual:label] ? (NSControl *)v : Control(v, label);
    if (found) {
      return found;
    }
  }
  return nil;
}
static void TestInspector(void) {
  NSRect area = NSMakeRect(0, 0, 1000, 800);
  Expect(SRInspectorSide(NSMakeRect(100, 0, 400, 800), 320, area) == 508, @"right");
  Expect(SRInspectorSide(NSMakeRect(600, 0, 400, 800), 320, area) == 272, @"left");
  Expect(isnan(SRInspectorSide(NSMakeRect(300, 0, 400, 800), 320, area)), @"no room");

  SRServer *server = [[SRServer alloc] init];
  SRRequest *r = [SRRequest new];
  r.request = @{ @"argv": @[ @"/x/Showcase.app" ], @"owner": @"claude", @"env": @[ @"CLOCK_DATE=5", @"SKYROOM_SETTINGS=keyboard=software", @"PATH=/bin" ], @"variables": @{ @"TOKEN": @"1", @"SKYROOM_SETTINGS": @"appearance=dark" } };
  r.env = @[ @"CLOCK_DATE=5" ];
  r.title = @"Showcase";
  SRSession *s = r.session = Session(NO);
  [s setValue:@YES forKey:@"_takesScripts"];
  Start(server, r);
  NSMutableDictionary *same = [[server requestAgain:r] mutableCopy];
  same[@"asLaunched"] = nil;
  Expect([same isEqual:r.request], @"started again otherwise, though it has told nothing");
  Tell(s, @{ @"settings": @{ @"bold-text": @"on" }, @"state": @"foreground" });
  [server toggleInspectorOf:r];
  NSView *view = s.inspector.contentView;
  Expect([server requestForWindow:s.inspector] == r, @"the inspector's keys aren't its window's");
  NSArray *may = [Enabled(view) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT (SELF IN %@)", @[ @"Inspector", @"Orientation", @"Language", @"Keyboard", @"Animations", @"Accessibility", @"Location", @"App’s date", @"Time zone", @"Status bar" ]]];
  Expect([may isEqual:(@[ @"Take Over", @"Copy for Agent" ])], [@"while looking one can use " stringByAppendingString:[may componentsJoinedByString:@", "]]);
  [server apply:@{ @"date": [NSDate date] } to:r];
  Expect(!r.nextDate, @"a change while looking");
  s.inspector.onTakeOver();
  [server controlChanged:[NSNotification notificationWithName:SRSessionControlDidChangeNotification object:s]];
  Expect([Enabled(view) containsObject:@"Reset Run"], @"in control one can't use everything");
  [server apply:@{ @"date": NSNull.null } to:r];
  Expect([Enabled(view) containsObject:@"Relaunch Now"], @"no relaunch for a new date");
  NSDictionary *again = [server requestAgain:r];
  Expect([again[@"env"] isEqual:@[ @"PATH=/bin" ]] && [again[@"variables"] isEqual:(@{ @"TOKEN": @"1", @"SKYROOM_SETTINGS": @"bold-text=on" })], [@"started again with " stringByAppendingString:again.description]);
  NSDictionary *first = r.request;
  r.request = again;
  r.request = [server requestAgain:r];
  Expect([[server requestAsLaunched:r] isEqual:first], @"skyroom relaunch starts it as a person has changed it");
  r.request = first;

  NSSegmentedControl *look = (NSSegmentedControl *)Control(view, @"Appearance");
  NSSlider *size = (NSSlider *)Control(view, @"Text size");
  look.selectedSegment = 1;
  [look sendAction:look.action to:look.target];
  size.integerValue = 9;
  [size sendAction:size.action to:size.target];
  [server refreshInspectors];
  Expect(look.selectedSegment == 0 && size.integerValue == 3, @"a change that the app hasn't taken is shown as if it had");

  SRMirrorWindow *w = (SRMirrorWindow *)s.window;
  s.inspector = nil;
  NSRect screen = NSScreen.mainScreen.visibleFrame;
  w.screenSize = NSMakeSize(3000, 600);
  w.scale = [w maxScaleIn:screen];
  [w setFrameOrigin:NSMakePoint(NSMinX(screen), NSMidY(screen))];
  CGFloat scale = w.scale;
  NSPoint origin = w.frame.origin;
  [server toggleInspectorOf:r];
  Expect(w.scale < scale && NSMaxX(s.inspector.frame) <= NSMaxX(screen) && NSMinX(s.inspector.frame) > NSMaxX(w.frame), @"without room beside it the window doesn't make some");
  s.inspector = nil;
  Expect(fabs(w.scale - scale) < 0.001 && fabs(w.frame.origin.x - origin.x) < 2 && fabs(w.frame.origin.y - origin.y) < 2, @"it doesn't get its place back");
  [server toggleInspectorOf:r];
  [w setFrameOrigin:NSMakePoint(NSMinX(w.frame), NSMinY(w.frame) - 40)];
  CGFloat moved = NSMinY(w.frame);
  [s.inspector place];
  s.inspector = nil;
  Expect(fabs(NSMinY(w.frame) - moved) < 2, @"a person's move is undone");
  [server toggleInspectorOf:r];
  w.scale = scale / 2;
  s.inspector = nil;
  Expect(fabs(w.scale - scale / 2) < 0.001, @"a person's size is undone");
  [server toggleInspectorOf:r];
  [s performSelector:@selector(leaveWindow)];
  Expect(!s.inspector, @"the inspector outlives its window");
}

// ---------------------------------------------------------------- its other tabs
static NSAlert *gSheet;   // the last one, which no window has got
static void (^gAnswer)(NSModalResponse response);
static void Sheets(void) {
  method_setImplementation(class_getInstanceMethod(NSAlert.class, @selector(beginSheetModalForWindow:completionHandler:)),
                           imp_implementationWithBlock(^(NSAlert *alert, NSWindow *window, void (^done)(NSModalResponse)) {
    gSheet = alert;
    gAnswer = ^(NSModalResponse response) {
      if (done) {
        done(response);
      }
    };
  }));
}
static BOOL Asks(NSString *title) {
  WaitFor(^BOOL {
    return gSheet != nil;
  });
  return [gSheet.messageText hasPrefix:title];
}
static void Answer(NSString *button) {
  NSArray *titles = gSheet.buttons.count ? [gSheet.buttons valueForKey:@"title"] : @[ @"OK" ];   // which it gets as it opens
  NSUInteger i = gSheet ? [titles indexOfObject:button] : NSNotFound;
  void (^answer)(NSModalResponse) = gAnswer;
  Expect(answer && i != NSNotFound, [NSString stringWithFormat:@"no \"%@\" in \"%@\"", button, gSheet.messageText]);
  gSheet = nil;
  gAnswer = nil;
  if (answer && i != NSNotFound) {
    answer(NSAlertFirstButtonReturn + (NSInteger)i);
  }
  for (int turn = 0; turn < 2; turn++) {   // what it leads to goes through the main queue
    __block BOOL done = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
      done = YES;
    });
    WaitFor(^BOOL {
      return done;
    });
  }
}
static BOOL Quiet(void) {   // no question comes
  [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
  return !gSheet;
}
static NSMenuItem *Item(SRServer *server, NSWindow *window, NSString *title) {
  NSMenu *menu = [NSMenu new];
  [server addTabsTo:menu];
  for (NSMenuItem *item in menu.itemArray) {
    item.representedObject = window;
    if ([server validateMenuItem:item] && [item.title isEqual:title]) {
      return item;
    }
  }
  return nil;
}

static NSString *gRefusal;
static NSArray *gStarted;   // [request, the one it replaces or null]
static SRServer *Server(void) {   // that starts nothing, but says so
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    method_setImplementation(class_getInstanceMethod(SRServer.class, @selector(start:replacing:opening:then:)),
                             imp_implementationWithBlock(^(SRServer *server, NSDictionary *request, SRRequest *before, SROpening opening, void (^done)(SRRequest *, NSString *)) {
      gStarted = @[ request, before ?: NSNull.null ];
      if (gRefusal) {
        done(nil, gRefusal);
      }
    }));
  });
  return [SRServer new];
}
static NSTask *gApps;   // a process to stop while its data is copied
static SRRequest *Run(SRServer *server, BOOL personal, NSString *profile) {
  SRRequest *r = [SRRequest new];
  r.request = @{ @"argv": @[ @"/nowhere/Notes.app/Notes" ], @"cwd": @"/", @"owner": personal ? SR_OWN : @"claude", @"env": @[], @"headless": @YES, @"profile": profile ?: @"default" };
  r.argv = r.request[@"argv"];
  r.title = @"Notes";
  r.bundleID = @"dev.test.notes";
  [r setValue:r.bundleID forKey:@"_identifier"];
  r.profile = profile;
  r.session = Session(personal);
  if (!gApps) {
    gApps = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/bin/sleep"] arguments:@[ @"600" ] error:nil terminationHandler:nil];
  }
  [r.session setValue:@(gApps.processIdentifier) forKey:@"_pid"];
  Start(server, r);
  return r;
}
static NSString *Data(NSString *profile) {
  NSString *container = [SREnvironment createContainerForIdentifier:@"dev.test.notes" profile:profile];
  [@"kept" writeToFile:[container stringByAppendingPathComponent:@"Documents/note"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  return [container stringByAppendingPathComponent:@"Documents/note"];
}

static void TestTabs(void) {
  SRServer *server = Server();
  SRRequest *r = Run(server, YES, nil);
  SRSession *s = r.session;
  [server toggle:SRTabLog of:r];
  SRInspector *inspector = s.inspector;
  Expect(inspector.shows == SRTabLog && inspector.tabs[SRTabLog].shown, @"the tab that was asked for doesn't show");
  Expect([Item(server, s.window, @"Hide Log").keyEquivalent isEqual:@"l"] && Item(server, s.window, @"Show Layers") && Item(server, s.window, @"Hide Inspector"), @"the menu says something else than there is");
  [NSApp sendAction:@selector(toggleTab:) to:server from:Item(server, s.window, @"Show Data")];
  Expect(s.inspector == inspector && inspector.shows == SRTabData && inspector.tabs[SRTabData].shown && !inspector.tabs[SRTabLog].shown, @"another tab opens another inspector, or both go on");
  [server toggle:SRTabData of:r];
  Expect(!s.inspector && !inspector.tabs[SRTabData].shown, @"the shortcut of the tab that shows doesn't close it");
  [server toggleInspectorOf:r];
  Expect(s.inspector.shows == SRTabData, @"the inspector doesn't open where it was left");
  [server toggle:SRTabLayers of:r];
  NSArray *words = [s.inspector.tabs[SRTabLayers] valueForKeyPath:@"_status.stringValue"];
  Expect([(NSString *)words containsString:@"SCRIPT_DISABLE"], [@"Layers of an app that takes no commands says " stringByAppendingString:(NSString *)words]);
  s.inspector = nil;
  [s closeWindow];
}

static void TestLog(NSString *dir) {
  NSString *path = [dir stringByAppendingString:@"/app.log"];
  [@"one\ntwo" writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
  SRLogView *view = [SRLogView new];
  view.shown = YES;
  [view show:nil why:@"Its output goes to the terminal that started it."];
  Expect([[view valueForKeyPath:@"_note.stringValue"] hasPrefix:@"Its output goes to the terminal"] && ![[view valueForKeyPath:@"_reveal.enabled"] boolValue], @"a run that a terminal waits for");
  NSString * (^text)(void) = ^NSString * {
    return [view valueForKeyPath:@"_text.string"];
  };
  BOOL (^becomes)(NSString *) = ^(NSString *what) {
    WaitFor(^BOOL {
      return [text() isEqual:what];
    });
    return [text() isEqual:what];
  };
  [view show:path why:nil];
  Expect(becomes(@"one\ntwo"), @"a line without its end isn't shown");
  NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:path];
  [file seekToEndOfFile];
  [file writeData:[@" and a half: ž" dataUsingEncoding:NSUTF8StringEncoding]];
  Expect(becomes(@"one\ntwo and a half: ž"), [@"the rest of a line: " stringByAppendingString:text()]);
  [file writeData:[@"\nthree\n" dataUsingEncoding:NSUTF8StringEncoding]];
  Expect(becomes(@"one\ntwo and a half: ž\nthree\n"), [@"what comes later: " stringByAppendingString:text()]);
  NSSearchField *filter = [view valueForKey:@"_filter"];
  filter.stringValue = @"HALF";
  [filter sendAction:filter.action to:filter.target];
  Expect([text() isEqual:@"two and a half: ž\n"], [@"filtered: " stringByAppendingString:text()]);
  filter.stringValue = @"nothing has this";
  [filter sendAction:filter.action to:filter.target];
  Expect(!text().length && [[view valueForKeyPath:@"_note.stringValue"] isEqual:@"No line matches the filter."], @"no line matches");
  filter.stringValue = @"";
  [filter sendAction:filter.action to:filter.target];
  [file truncateFileAtOffset:0];
  [file writeData:[@"new\n" dataUsingEncoding:NSUTF8StringEncoding]];
  Expect(becomes(@"new\n"), [@"a file that was emptied: " stringByAppendingString:text()]);
  NSMutableString *many = [NSMutableString stringWithString:@"first\n"];
  while (many.length < 3 << 20) {
    [many appendString:@"a line like all the others\n"];
  }
  [file writeData:[many dataUsingEncoding:NSUTF8StringEncoding]];
  WaitFor(^BOOL {
    return text().length > 100;
  });
  Expect(text().length <= 1 << 20 && [text() hasPrefix:@"a line like"] && [text() hasSuffix:@"others\n"], @"the end of a long log");
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
  view.shown = NO;
  view.shown = YES;
  Expect([[view valueForKeyPath:@"_note.stringValue"] isEqual:@"The file with its output is gone."], @"a log that is gone");
}

// An app with a window, a list and two cards in it, and a clear window over it all.
@interface Layered : NSObject
@property SRLayerMirror *layerMirror;
@property (copy) void (^observer)(SRLayerMirror *, NSDictionary *);
@property BOOL takesScripts, inControl;
@property (getter=isUsable) BOOL usable;
@property (getter=isSuspended) BOOL suspended;
@property NSArray *edit;
@property NSView *over;
@property int more;   // elements at the card's middle than two
@property NSArray<NSString *> *says;   // [key, text] to any script instead, @[]: nothing
@end
@implementation Layered
- (instancetype)init {
  self = [super init];
  _usable = _takesScripts = YES;
  return self;
}
- (id)addLayerObserver:(void (^)(SRLayerMirror *, NSDictionary *))observer {
  _layerMirror = [SRLayerMirror new];
  _observer = observer;
  return observer;
}
- (void)removeLayerObserver:(id)token {
  _observer = token ? nil : _observer;
}
- (void)send:(NSArray *)nodes full:(BOOL)full {
  _observer(_layerMirror, [_layerMirror applyBatch:@{ @"full": @(full), @"nodes": nodes }]);
}
- (void)draws {
  NSArray *color = @[ @0.9, @0.9, @0.95, @1 ];
  [self send:@[ @{ @"id": @1, @"class": @"Screen", @"bounds": @[ @0, @0, @400, @800 ], @"position": @[ @200, @400 ], @"sublayers": @[ @2, @6 ] },
                @{ @"id": @2, @"class": @"UIWindowLayer", @"view": @"UIWindow", @"bounds": @[ @0, @0, @400, @800 ], @"position": @[ @200, @400 ], @"backgroundColor": color, @"sublayers": @[ @3 ] },
                @{ @"id": @3, @"class": @"CALayer", @"bounds": @[ @0, @0, @400, @800 ], @"position": @[ @200, @400 ], @"sublayers": @[ @4, @5 ] },
                @{ @"id": @4, @"class": @"CALayer", @"view": @"Card", @"bounds": @[ @0, @0, @360, @100 ], @"position": @[ @200, @150 ], @"backgroundColor": @[ @1, @1, @1, @1 ], @"cornerRadius": @12 },
                @{ @"id": @5, @"class": @"CALayer", @"view": @"Footer", @"bounds": @[ @0, @0, @460, @100 ], @"position": @[ @200, @700 ], @"backgroundColor": @[ @1, @1, @1, @1 ] },
                @{ @"id": @6, @"class": @"UIWindowLayer", @"view": @"UIWindow", @"bounds": @[ @0, @0, @400, @800 ], @"position": @[ @200, @400 ], @"sublayers": @[ @7 ] },
                @{ @"id": @7, @"class": @"CALayer", @"view": @"Overlay", @"viewController": @"OverlayController", @"bounds": @[ @0, @0, @400, @800 ], @"position": @[ @200, @400 ], @"backgroundColor": @[ @0, @0, @0, @0 ] } ] full:YES];
}
- (SRLayerMirror *)detachLayerMirror {
  SRLayerMirror *held = _layerMirror;
  _layerMirror = [held clone];
  return held;
}
- (BOOL)editLayer:(NSNumber *)nid key:(NSString *)key value:(id)value {
  _edit = _inControl ? @[ nid, key, value ?: NSNull.null ] : nil;
  return _inControl;
}
- (void)showOver:(NSView *)view {
  _over = view;
  view.frame = NSMakeRect(0, 0, 200, 400);
}
- (void)whenUsable:(dispatch_block_t)block {
}
- (id)runScript:(NSString *)source flags:(uint32_t)flags output:(void (^)(NSString *, NSString *))output {
  if (_says) {
    if (_says.count) {
      output(_says[0], _says[1]);
    }
    return self;
  }
  NSDictionary * (^element)(NSString *, NSString *, int) = ^(NSString *name, NSString *value, int width) {
    return @{ @"role": @"button", @"name": name, @"value": value, @"locator": [NSString stringWithFormat:@"app.getByRole('button', { name: '%@' })", name], @"frame": @{ @"x": @20, @"y": @100, @"width": @(width), @"height": @40 } };
  };
  NSMutableArray *there = [NSMutableArray array];
  if ([source containsString:@"app.ax.at(200.000000, 150.000000)"]) {
    [there addObjectsFromArray:@[ element(@"Play", @"on", 40), element(@"The\nBear", @"", 360) ]];
    for (int i = 0; i < _more; i++) {
      [there addObject:element(@"Page", @"", 400)];
    }
  }
  output(@"result", [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:there options:0 error:nil] encoding:NSUTF8StringEncoding]);
  return self;
}
- (void)cancel:(NSString *)why {
}
@end
static void Press(NSControl *control, BOOL on) {
  if ([control isKindOfClass:NSButton.class]) {
    ((NSButton *)control).state = on ? NSControlStateValueOn : NSControlStateValueOff;
  }
  [control sendAction:control.action to:control.target];
}
static NSString *Described(SRLayersView *view) {
  __block NSString *said = nil;
  [view describeForAgent:^(NSString *text) {
    said = text ?: @"";
  }];
  WaitFor(^BOOL {
    return said != nil;
  });
  return said;
}
// A gesture of the pointer over the layers.
@interface Pointer : NSObject
@property NSPoint locationInWindow;
@property NSEventModifierFlags modifierFlags;
@property CGFloat deltaX, deltaY, scrollingDeltaX, scrollingDeltaY, magnification;
@property BOOL hasPreciseScrollingDeltas;
@property NSInteger clickCount;
@end
@implementation Pointer
@end
static NSEvent *At(CGFloat x, CGFloat y, void (^with)(Pointer *)) {
  Pointer *pointer = [Pointer new];
  pointer.locationInWindow = NSMakePoint(x, y);
  pointer.clickCount = 1;
  if (with) {
    with(pointer);
  }
  return (NSEvent *)pointer;
}
static void TestLayers(void) {
  Layered *app = [Layered new];
  SRLayersView *view = [SRLayersView new];
  NSString * (^status)(void) = ^NSString * {
    return [view valueForKeyPath:@"_status.stringValue"];
  };
  [view show:(SRSession *)app];
  Expect(!app.observer, @"a tab that isn't shown has the app send its layers");
  view.shown = YES;
  Expect([status() isEqual:@"Waiting for the app…"], status());
  [app draws];
  NSView *canvas = app.over;
  Expect(![canvas hitTest:NSMakePoint(100, 200)], @"the app's screen takes no clicks while the tab is open");
  Expect(!Described(view).length, @"an agent gets a view though none is picked");
  Press([view valueForKey:@"_pick"], YES);
  Expect([canvas hitTest:NSMakePoint(100, 200)] == canvas, @"Pick takes no clicks");
  NSNumber * (^click)(CGFloat, CGFloat) = ^(CGFloat x, CGFloat y) {
    [canvas mouseDown:At(x, y, nil)];
    [canvas mouseUp:At(x, y, nil)];
    return (NSNumber *)[view valueForKey:@"_selected"];
  };
  [canvas mouseMoved:At(100, 325, nil)];
  Expect(CGRectEqualToRect([[canvas valueForKey:@"_hover"] frame], CGRectMake(10, 300, 180, 50)), @"the pointer over the card doesn't outline it");
  NSMutableArray *clicked = [NSMutableArray array];
  for (int i = 0; i < 6; i++) {
    [clicked addObject:click(100, 325)];
  }
  Expect([clicked isEqual:@[ @4, @2, @7, @6, @3, @4 ]], [@"clicks on the card under a clear window pick " stringByAppendingString:[clicked componentsJoinedByString:@", "]]);
  CGRect outline = [[canvas valueForKey:@"_outline"] frame];
  Expect(CGRectEqualToRect(outline, CGRectMake(10, 300, 180, 50)), [@"the outline is at " stringByAppendingString:NSStringFromRect(outline)]);
  Expect(![Enabled(view) containsObject:@"Clips to bounds"] && [Enabled(view) containsObject:@"Copy for Agent"],
         [@"while looking one can use " stringByAppendingString:[Enabled(view) componentsJoinedByString:@", "]]);
  void (^edit)(NSNumber *, NSString *, id) = [view valueForKeyPath:@"_attributes.onEdit"];
  edit(@4, @"cornerRadius", @16);
  NSString *text = Described(view);
  Expect(!app.edit && ![text containsString:@"by hand"], @"an edit while looking");
  NSString *play = @"\n- button “Play”, value “on”, app.getByRole('button', { name: 'Play' }), x 20, y 100, 40 × 40\n- button “The Bear”, ";
  for (NSString *has in @[ @"clicked on the app’s screen at 200, 150", @"\nThe layer: Card, #4", @"UIWindow > Card", @"x 20, y 100, 360 × 100", [@"\nAccessibility elements at 200, 150, the smallest first. Some may be covered:" stringByAppendingString:play] ]) {
    Expect([text containsString:has], [NSString stringWithFormat:@"Copy for Agent leaves out %@:\n%@", has, text]);
  }
  for (NSNumber *more in @[ @8, @9 ]) {
    app.more = more.intValue;
    text = Described(view);
    Expect([text componentsSeparatedByString:@"\n- button"].count == 11 && [text containsString:@"\n- and 1 more, which `app.ax.at` lists too"] == (app.more == 9), text);
  }
  app.more = 0;
  for (NSArray *says in @[ @[], @[ @"exception", @"no" ], @[ @"result", @"null" ], @[ @"result", @"[]" ] ]) {
    app.says = says;
    text = Described(view);
    Expect([text hasSuffix:[says.lastObject isEqual:@"[]"] ? @"\nNo accessibility element is at 200, 150." : @"\nThe accessibility elements there couldn’t be read."], [NSString stringWithFormat:@"after %@ an agent gets\n%@", says, text]);
  }
  app.says = nil;
  id tree = [view valueForKey:@"_tree"];
  for (NSString *filter in @[ @"nothing has it", @"" ]) {
    [[tree valueForKey:@"_search"] setStringValue:filter];
    [tree controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:nil]];
    Expect([[tree valueForKeyPath:@"_outline.numberOfRows"] integerValue] == (filter.length ? 0 : 6), @"the rows that the filter leaves");
    [tree setValue:@YES forKey:@"showsAllLayers"];
    [tree setValue:@NO forKey:@"showsAllLayers"];
    Expect([[view valueForKey:@"_selected"] isEqual:@4], @"what the filter hides isn't selected any more");
  }
  Expect([[tree valueForKeyPath:@"_outline.selectedRow"] integerValue] == 1, @"the selected view isn't found again without the filter");
  [tree setValue:@YES forKey:@"showsAllLayers"];
  ((void (*)(id, SEL, NSNumber *, NSValue *))objc_msgSend)(view, @selector(select:at:), @3, nil);
  [tree setValue:@NO forKey:@"showsAllLayers"];
  [tree setValue:@YES forKey:@"showsAllLayers"];
  NSOutlineView *rows = [tree valueForKey:@"_outline"];
  Expect([[view valueForKey:@"_selected"] isEqual:@3] && [[rows itemAtRow:rows.selectedRow] isEqual:@3], @"the tree marks another layer than the one selected");
  [tree setValue:@NO forKey:@"showsAllLayers"];
  ((void (*)(id, SEL, NSNumber *, NSValue *))objc_msgSend)(view, @selector(select:at:), @4, nil);
  Expect([Described(view) hasPrefix:@"A person has selected a layer."] && [Described(view) containsString:play], [@"without a click an agent isn't told what is in the middle of the layer: " stringByAppendingString:Described(view)]);

  app.inControl = YES;
  [view show:(SRSession *)app];
  edit(@4, @"cornerRadius", @16);
  [app send:@[ @{ @"id": @4, @"cornerRadius": @16 } ] full:NO];
  edit(@4, @"cornerRadius", @20);
  Expect([Described(view) containsString:@"Card #4: cornerRadius from 12 to 20 (now 16)"], Described(view));

  NSSegmentedControl *look = [view valueForKey:@"_look"];
  void (^lookAt)(NSInteger) = ^(NSInteger segment) {
    look.selectedSegment = segment;
    Press(look, YES);
  };
  SRLayerScene * (^scene)(void) = ^SRLayerScene * {
    return [canvas valueForKey:@"scene"];
  };
  [canvas magnifyWithEvent:At(150, 300, ^(Pointer *p) {
    p.magnification = 1;
  })];
  Expect(look.selectedSegment == 1 && scene().zoom == 1, @"a pinch while picking doesn't zoom into the layers in 2D");
  Expect(CGPointEqualToPoint([scene() screenPointAt:CGPointMake(150, 300) ofNode:@1], CGPointMake(300, 200)), @"what is under the pointer moves in a pinch");
  Expect([[canvas valueForKey:@"_outline"] isHidden] && ![[view valueForKeyPath:@"_attributes.editable"] boolValue], @"layers of a moment can be edited, or are outlined twice");
  CGPoint pan = scene().pan;
  [canvas scrollWheel:At(150, 300, ^(Pointer *p) {
    p.scrollingDeltaX = 3;
    p.scrollingDeltaY = -5;
    p.hasPreciseScrollingDeltas = YES;
  })];
  Expect(CGPointEqualToPoint(scene().pan, CGPointMake(pan.x + 3, pan.y + 5)), @"two fingers don't move it with them");
  [canvas scrollWheel:At(150, 300, ^(Pointer *p) {
    p.scrollingDeltaY = 1;
  })];
  Expect(CGPointEqualToPoint(scene().pan, CGPointMake(pan.x + 3, pan.y - 5)), @"a mouse wheel doesn't move it");
  for (NSNumber *lines in @[ @1000, @(-1000) ]) {
    [canvas scrollWheel:At(150, 300, ^(Pointer *p) {
      p.scrollingDeltaY = lines.doubleValue;
      p.modifierFlags = NSEventModifierFlagOption;
    })];
    Expect(scene().zoom == (lines.intValue > 0 ? 16 : 0.1), [NSString stringWithFormat:@"⌥ and the wheel zoom to %g", scene().zoom]);
  }
  NSSegmentedControl *zoom = [view valueForKey:@"_zoom"];
  zoom.trackingMode = NSSegmentSwitchTrackingSelectOne;   // a momentary one has a segment only while a click is on it
  NSMutableArray *zooms = [NSMutableArray array];
  for (NSNumber *segment in @[ @1, @2, @0, @0, @3 ]) {
    zoom.selectedSegment = segment.integerValue;
    Press(zoom, YES);
    [zooms addObject:@(scene().zoom)];
  }
  Expect([zooms isEqual:@[ @1, @1.5, @1, @0.75, @0.5 ]] && CGPointEqualToPoint(scene().pan, CGPointZero), [@"the zoom buttons give " stringByAppendingString:[zooms componentsJoinedByString:@", "]]);

  scene().pan = CGPointMake(60, 0);
  [canvas mouseDown:At(50, 50, nil)];
  [canvas mouseUp:At(50, 50, ^(Pointer *p) {
    p.clickCount = 2;
  })];
  Expect(CGPointEqualToPoint(scene().pan, CGPointZero), @"a double click beside the screen, where a layer sticks out of it, doesn't put it back");

  void (^drag)(NSEventModifierFlags) = ^(NSEventModifierFlags flags) {
    [canvas mouseDown:At(100, 100, nil)];
    [canvas mouseDragged:At(190, 190, ^(Pointer *p) {
      p.deltaX = 90;
      p.deltaY = 1000;
      p.modifierFlags = flags;
    })];
    [canvas mouseUp:At(190, 190, nil)];
  };
  drag(NSEventModifierFlagShift);
  Expect(look.selectedSegment == 2 && fabs(scene().yaw - M_PI / 6) < 0.001 && !scene().pitch, @"a drag with Shift doesn't turn it about its vertical axis alone");
  drag(0);
  Expect(fabs(scene().yaw - M_PI / 3) < 0.001 && scene().pitch == M_PI_2, @"a drag doesn't turn it, or turns it upside down");
  lookAt(2);
  NSSlider *levels = [view valueForKey:@"_levels"];
  Expect(levels.maxValue > 1 && levels.doubleValue == levels.maxValue, @"at first not all layers show");
  Expect(scene().yaw > 0 && scene().yaw < 0.5 && CGPointEqualToPoint(scene().pan, CGPointZero), @"3D doesn't go back to where it starts");
  CALayer *card = [[[scene() valueForKey:@"_planes"] objectForKey:@4] valueForKey:@"plane"];
  CGPoint seen = [card convertPoint:CGPointMake(180, 50) toLayer:canvas.layer];
  Expect([click(seen.x, seen.y) isEqual:@4] && [click(seen.x, seen.y) isEqual:@2], [NSString stringWithFormat:@"clicks on the card in 3D pick %@", [view valueForKey:@"_selected"]]);
  [canvas mouseUp:At(1, 1, nil)];
  Expect([click(seen.x, seen.y) isEqual:@4] && [Described(view) containsString:@"clicked on the app’s screen at 200, 150"], Described(view));

  Expect([status() hasPrefix:@"As it was at "] && ![status() containsString:@"changed"], status());
  [app send:@[ @{ @"id": @3, @"sublayers": @[ @5 ] } ] full:NO];
  Expect([status() hasSuffix:@"The app has changed since."] && [[view valueForKey:@"_selected"] isEqual:@4] && [Described(view) containsString:@"The app has changed since"], status());
  CGFloat yaw = scene().yaw = 1;
  Press([view valueForKey:@"_refresh"], YES);
  Expect(look.selectedSegment == 2 && scene().yaw == yaw && ![status() containsString:@"changed"] && ![view valueForKey:@"_selected"], [@"after a refresh: " stringByAppendingString:status()]);
  lookAt(0);
  Expect(!scene() && [status() isEqual:@"6 layers"] && [[view valueForKeyPath:@"_attributes.editable"] boolValue], [@"live again: " stringByAppendingString:status()]);
  Expect([Described(view) containsString:@"#4: cornerRadius from 12 to 20 (the layer is gone)"], Described(view));
  lookAt(2);

  void (^gone)(SRLayerMirror *, NSDictionary *) = app.observer;
  gone(app.layerMirror, nil);
  [view show:nil];
  Expect(!canvas.superview && ![canvas valueForKey:@"scene"] && [status() hasPrefix:@"The app has ended."], [@"after its end: " stringByAppendingString:status()]);
  Expect([[view valueForKeyPath:@"_tree.view.hidden"] isEqual:@NO] && ![[view valueForKeyPath:@"_attributes.editable"] boolValue], @"the last layers of an app that has ended");
  Layered *next = [Layered new];
  [view show:(SRSession *)next];
  Expect(next.observer && [status() isEqual:@"Waiting for the app…"] && !Described(view).length, @"the next run in the window doesn't start afresh");
  view.frame = NSMakeRect(0, 0, 320, 800);
  [view layoutSubtreeIfNeeded];
  NSView *line = [view valueForKey:@"_status"], *copy = [view valueForKey:@"_copy"];
  Expect(NSMinY([line convertRect:line.bounds toView:view]) > 700 && NSMinY([copy convertRect:copy.bounds toView:view]) > 650, @"without layers it isn't at the top");
  view.shown = NO;
  Expect(!next.observer, @"an app goes on sending its layers to a tab that is gone");
}

static NSDictionary *Node(int nid, NSArray *frame, NSArray *sublayers, NSDictionary *more) {
  double x = [frame[0] doubleValue], y = [frame[1] doubleValue], w = [frame[2] doubleValue], h = [frame[3] doubleValue];
  NSMutableDictionary *node = [@{ @"id": @(nid), @"class": @"CALayer", @"bounds": @[ @0, @0, @(w), @(h) ], @"position": @[ @(x + w / 2), @(y + h / 2) ], @"sublayers": sublayers } mutableCopy];
  [node addEntriesFromDictionary:more];
  return node;
}
// Blurs, glass as SwiftUI and as UIKit has it, and a card over a button, all over rows.
static void TestPicking(void) {
  NSDictionary *look = @{ @"backgroundColor": @[ @1, @1, @1, @1 ] }, *glass = @{ @"kind": @"backdrop", @"filters": @[ @"glassBackground" ] };
  NSData *captures = [NSKeyedArchiver archivedDataWithRootObject:@{ @"captureOnly": @YES } requiringSecureCoding:YES error:nil];
  SRLayerMirror *mirror = [SRLayerMirror new];
  [mirror applyBatch:@{ @"full": @YES, @"nodes": @[
    Node(1, @[ @0, @0, @400, @800 ], @[ @2 ], nil),
    Node(2, @[ @0, @0, @400, @800 ], @[ @3, @4, @8, @14, @22, @23, @24, @30, @31 ], look),
    Node(3, @[ @(-50), @0, @500, @300 ], @[], look),
    Node(4, @[ @20, @10, @360, @60 ], @[ @5, @6 ], nil),   // a blur, then what is on it
    Node(5, @[ @0, @0, @360, @60 ], @[], @{ @"kind": @"backdrop", @"filters": @[ @"gaussianBlur" ] }),
    Node(6, @[ @0, @0, @360, @60 ], @[ @7 ], nil),
    Node(7, @[ @300, @10, @40, @40 ], @[], look),
    Node(8, @[ @0, @100, @200, @60 ], @[ @9, @11 ], nil),   // SwiftUI: what is on the glass, then the glass
    Node(9, @[ @0, @0, @200, @60 ], @[ @10 ], nil),
    Node(10, @[ @80, @20, @40, @20 ], @[], look),
    Node(11, @[ @0, @0, @200, @60 ], @[ @12 ], nil),
    Node(12, @[ @0, @0, @200, @60 ], @[], glass),
    Node(14, @[ @0, @200, @400, @60 ], @[ @15, @17 ], nil),   // UIKit: a bar's glass is only as large as its button
    Node(15, @[ @0, @0, @400, @60 ], @[ @16, @21 ], nil),
    Node(16, @[ @180, @20, @40, @20 ], @[], look),
    Node(17, @[ @0, @0, @400, @60 ], @[ @18 ], @{ @"zPosition": @(-1) }),
    Node(18, @[ @0, @0, @400, @60 ], @[ @20 ], glass),
    Node(20, @[ @0, @0, @0, @0 ], @[], @{ @"kind": @"sdfElement", @"matches": @21 }),
    Node(21, @[ @10, @10, @40, @40 ], @[], nil),
    Node(22, @[ @100, @320, @100, @30 ], @[], look),   // a button
    Node(23, @[ @50, @300, @300, @100 ], @[], look),   // under a card
    Node(24, @[ @110, @325, @20, @10 ], @[], look),
    Node(30, @[ @150, @500, @40, @20 ], @[], look),   // a row's text, and a menu over it
    Node(31, @[ @100, @480, @200, @60 ], @[ @32 ], look),
    Node(32, @[ @0, @0, @200, @60 ], @[ @33 ], nil),
    Node(33, @[ @10, @25, @20, @10 ], @[], look),
    Node(34, @[ @0, @0, @400, @800 ], @[], @{ @"kind": @"backdrop", @"filters": @[ @"gaussianBlur" ], @"extras": captures })
  ] }];
  [mirror applyBatch:@{ @"nodes": @[ @{ @"id": @1, @"sublayers": @[ @2, @34 ] } ] }];
  SRLayerScene *scene = [[SRLayerScene alloc] initWithMirror:[mirror clone]];
  CALayer *view = [CALayer layer];
  view.frame = CGRectMake(0, 0, 400, 800);
  view.geometryFlipped = YES;
  [view addSublayer:scene.cameraLayer];
  [scene layoutInSize:view.frame.size];
  [scene turn:YES];
  scene.showsWireframes = NO;
  NSDictionary<NSArray *, NSNumber *> *picks = @{
    @[ @5, @40 ]: @3, @[ @200, @40 ]: @5, @[ @340, @40 ]: @7,
    @[ @100, @130 ]: @10, @[ @20, @130 ]: @12,
    @[ @200, @230 ]: @16, @[ @100, @230 ]: @3, @[ @30, @230 ]: @18,
    @[ @180, @335 ]: @23, @[ @120, @330 ]: @24, @[ @170, @510 ]: @31,
  };
  for (NSArray *at in picks) {
    NSNumber *is = picks[at];
    CGPoint p = CGPointMake([at[0] doubleValue], [at[1] doubleValue]);
    Expect([[mirror nodesAtPoint:p].firstObject isEqual:is], [NSString stringWithFormat:@"at %@ one sees #%@, not #%@", [at componentsJoinedByString:@", "], is, [mirror nodesAtPoint:p].firstObject]);
    scene.yaw = scene.pitch = 0.001;
    CALayer *plane = [[[scene valueForKey:@"_planes"] objectForKey:is] valueForKey:@"plane"];
    CGPoint q = [plane convertPoint:[mirror.nodes[is].layer convertPoint:p fromLayer:mirror.rootLayer] toLayer:view];
    Expect([[scene nodesAtPoint:q].firstObject isEqual:is], [NSString stringWithFormat:@"at %@ one sees #%@ in 3D, not #%@", [at componentsJoinedByString:@", "], is, [scene nodesAtPoint:q].firstObject]);
  }
  Expect(![mirror nodesAtPoint:CGPointMake(-5, 40)].count && ![scene nodesAtPoint:CGPointMake(-500, 40)].count, @"one picks what is beside the screen");
}

// An app that gives a picture, 2 pixels a point, and its elements when asked to.
static void (^gPicture)(void), (^gElements)(NSArray *);
static NSPasteboard *gPasteboard;   // not the Mac's
static NSDictionary *There(NSString *name, NSString *ident, CGRect f) {
  NSDictionary *frame = @{ @"x": @(f.origin.x), @"y": @(f.origin.y), @"width": @(f.size.width), @"height": @(f.size.height) };
  return @{ @"role": @"button", @"name": name, @"id": ident, @"value": @"", @"frame": frame, @"visibleFrame": frame, @"locator": [NSString stringWithFormat:@"app.getByText('%@')", name] };
}
static NSArray *Screen(void) {
  return @[ There(@"", @"", CGRectMake(350, 400, 30, 30)), There(@"Card", @"card", CGRectMake(20, 100, 360, 200)), There(@"Play", @"", CGRectMake(40, 120, 80, 40)),
            There(@"", @"like", CGRectMake(140, 120, 80, 40)), There(@"Settings", @"Settings", CGRectMake(20, 700, 100, 40)) ];
}
static NSData *Blank(void) {
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:804 pixelsHigh:1748 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                                                              colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
  memset(rep.bitmapData, 0xff, (size_t)(rep.bytesPerRow * rep.pixelsHigh));
  return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}
static void Answering(void) {
  gPasteboard = [NSPasteboard pasteboardWithUniqueName];
  method_setImplementation(class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard)), imp_implementationWithBlock(^(id c) {
    return gPasteboard;
  }));
  method_setImplementation(class_getInstanceMethod(SRSession.class, @selector(takeScreenshot:scale:clip:then:)),
                           imp_implementationWithBlock(^(SRSession *s, NSString *type, double scale, CGRect clip, void (^done)(NSData *, double, NSString *)) {
    gPicture = ^{
      done(Blank(), 2, nil);
    };
  }));
  method_setImplementation(class_getInstanceMethod(SRSession.class, @selector(runScript:flags:output:)),
                           imp_implementationWithBlock(^id(SRSession *s, NSString *source, uint32_t flags, void (^output)(NSString *, NSString *)) {
    Expect([source containsString:@"app.ax.at()"], source);
    gElements = ^(NSArray *elements) {
      output(elements ? @"result" : @"exception", elements ? [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:elements options:0 error:nil] encoding:NSUTF8StringEncoding] : @"no");
    };
    return s;
  }));
}
static NSEvent *On(NSEventType type, CGFloat x, CGFloat y, SRSession *s) {   // at a point of the app's screen
  NSPoint p = [s.marking convertPoint:NSMakePoint(x, y) toView:nil];
  return [NSEvent mouseEventWithType:type location:p modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:0 clickCount:1 pressure:1];
}
static void DragOver(SRSession *s, CGRect box) {
  [s.marking mouseDown:On(NSEventTypeLeftMouseDown, CGRectGetMaxX(box), CGRectGetMinY(box), s)];
  [s.marking mouseDragged:On(NSEventTypeLeftMouseDragged, CGRectGetMidX(box), CGRectGetMidY(box), s)];
  [s.marking mouseDragged:On(NSEventTypeLeftMouseDragged, CGRectGetMinX(box), CGRectGetMaxY(box), s)];
  [s.marking mouseUp:On(NSEventTypeLeftMouseUp, CGRectGetMinX(box), CGRectGetMaxY(box), s)];
}
@interface SRSession (Ends)
- (void)exited:(int)status;
@end
static void TestMarking(void) {
  Answering();
  SRServer *server = [SRServer new];
  SRRequest *(^run)(void) = ^{
    SRRequest *r = [SRRequest new];
    r.title = @"Showcase";
    r.argv = @[ @"/nowhere/Showcase" ];
    r.request = @{ @"argv": r.argv, @"env": @[], @"cwd": @"/" };
    r.session = Session(YES);
    [r.session setValue:@YES forKey:@"ready"];
    [r.session setValue:[NSValue valueWithSize:NSMakeSize(402, 874)] forKey:@"contentSize"];
    Start(server, r);
    return r;
  };
  NSString *(^copied)(void) = ^{
    return [gPasteboard stringForType:NSPasteboardTypeString];
  };
  void (^settle)(void) = ^{
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  };
  // Marks with `mark`, writes `note` and copies, all before the app has answered. What an agent gets.
  NSString *(^marked)(SRRequest *, dispatch_block_t, NSString *, NSArray *) = ^(SRRequest *r, dispatch_block_t mark, NSString *note, NSArray *elements) {
    [gPasteboard clearContents];
    [server markOn:r];
    mark();
    [[r.session.marking valueForKey:@"_note"] setStringValue:note];
    [(id<NSTextFieldDelegate>)r.session.marking control:[NSControl new] textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)];
    gPicture();
    settle();
    Expect(!copied() && r.session.marking, @"it is copied without the elements");
    gElements(elements);
    WaitFor(^BOOL {
      return copied() != nil;
    });
    Expect(!r.session.marking, @"marking goes on after the copy");
    return copied() ?: @"";
  };

  SRRequest *r = run();
  SRSession *s = r.session;
  NSView<NSTextInputClient> *view = [s valueForKey:@"_view"];
  Hold(s);
  Got();
  [gPasteboard setString:@"mine" forType:NSPasteboardTypeString];
  [server markOn:r];
  Expect([Got() isEqual:@"lift, release 0"], @"what was held stays held while a person marks");
  Expect([view hitTest:[view.superview convertPoint:NSMakePoint(50, 50) fromView:view]] == s.marking, @"a click doesn't get to the marking");
  Hold(s);
  DragOver(s, CGRectMake(30, 110, 200, 60));
  [s.marking keyDown:Key(NSEventTypeKeyDown, @"a", 0, 0)];
  Expect(!Got().length, @"the app gets what a person does while they mark");
  [s.marking keyDown:Key(NSEventTypeKeyDown, @"\e", 53, 0)];
  Expect(!s.marking, @"Esc doesn't end it");
  gPicture();
  gElements(Screen());
  settle();
  Expect([copied() isEqual:@"mine"], @"Esc copies something");
  Hold(s);
  Expect([Got() isEqual:@"touch, press 0"], @"the app gets no input after the marking");
  [server markOn:r];
  DragOver(s, CGRectMake(30, 110, 200, 60));
  [(id<NSTextFieldDelegate>)s.marking control:[NSControl new] textView:[NSTextView new] doCommandBySelector:@selector(cancelOperation:)];
  Expect(!s.marking, @"Esc in the note doesn't end it");
  [server markOn:r];
  [server markOn:r];
  Expect(!s.marking, @"the command doesn't end it");

  NSString *text = marked(r, ^{
    DragOver(s, CGRectMake(30, 110, 200, 60));
  }, @" too close ", Screen());
  for (NSString *has in @[ @"They say: “too close”\n", @", identifier “like”, app.getByText('')", @"The place, in points: x 30, y 110, 200 × 60\n", @" in reading order. Some may be covered:\n- button “Play”, app.getByText('Play'), x 40, y 120, 80 × 40\n- button, ",
                           [NSString stringWithFormat:@" eval %@ \"app.snapshot()\"\n", r.launchID], @"/nowhere/Showcase" ]) {
    Expect([text containsString:has], [NSString stringWithFormat:@"the mark leaves out %@:\n%@", has, text]);
  }
  Expect(![text containsString:@"Card"] && ![text containsString:@"Settings"], [@"the mark tells of what is hardly in the box:\n" stringByAppendingString:text]);
  NSRange from = [text rangeOfString:@"red box: "], rest = NSMakeRange(NSMaxRange(from), text.length - NSMaxRange(from));
  NSString *path = [[text substringWithRange:rest] componentsSeparatedByString:@"\n"].firstObject;
  NSBitmapImageRep *rep = (NSBitmapImageRep *)[NSBitmapImageRep imageRepWithContentsOfFile:path];
  BOOL (^red)(NSInteger, NSInteger) = ^BOOL(NSInteger x, NSInteger y) {
    NSColor *c = [[rep colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    return c.redComponent - c.blueComponent > 0.3;
  };
  Expect(rep.pixelsWide == 804 && rep.pixelsHigh == 1748 && red(58, 280) && red(262, 218) && !red(262, 280) && !red(262, 1748 - 218), [@"the box isn't in the picture of:\n" stringByAppendingString:text]);
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];

  text = marked(r, ^{
    DragOver(s, CGRectMake(300, 200, 40, 40));
  }, @"", Screen());
  Expect([text containsString:@"This one is around it:\n- button “Card”"] && ![text containsString:@"They say"], [@"a box within the card:\n" stringByAppendingString:text]);
  text = marked(r, ^{
    DragOver(s, CGRectMake(200, 500, 100, 100));
  }, @"", Screen());
  Expect([text containsString:@"\nNo accessibility element is there.\n"], [@"a box with no element:\n" stringByAppendingString:text]);
  text = marked(r, ^{
    [s.marking mouseDown:On(NSEventTypeLeftMouseDown, 50, 710, s)];
    [s.marking mouseUp:On(NSEventTypeLeftMouseUp, 50, 710, s)];
  }, @"", Screen());
  Expect([text containsString:@"The place, in points: x 20, y 700, 100 × 40\n"] && [text containsString:@"covered:\n- button “Settings”, identifier “Settings”"], [@"a click on an element:\n" stringByAppendingString:text]);
  text = marked(r, ^{
    [s.marking mouseDown:On(NSEventTypeLeftMouseDown, 360, 410, s)];
    [s.marking mouseUp:On(NSEventTypeLeftMouseUp, 360, 410, s)];
  }, @"", Screen());
  Expect([text containsString:@"covered:\n- button, app.getByText(''), x 350, y 400, 30 × 30\n"], [@"a click on an element without a name:\n" stringByAppendingString:text]);
  text = marked(r, ^{
    [s.marking mouseDown:On(NSEventTypeLeftMouseDown, 400, 500, s)];
    [s.marking mouseUp:On(NSEventTypeLeftMouseUp, 400, 500, s)];
  }, @"", nil);
  Expect([text containsString:@"x 378, y 478, 24 × 44\n"] && [text containsString:@"couldn’t be read."], [@"a click when the app doesn't answer:\n" stringByAppendingString:text]);

  [gPasteboard clearContents];
  [gPasteboard setString:@"mine" forType:NSPasteboardTypeString];
  NSView *canvas = [NSView new], *other = [NSView new];   // the tab Layers has one there
  [s showOver:canvas];
  [server markOn:r];
  [s showOver:other];
  Expect([view hitTest:[view.superview convertPoint:NSMakePoint(50, 50) fromView:view]] == s.marking, @"what the inspector shows over the screen is over the marking");
  [canvas removeFromSuperview];
  [other removeFromSuperview];
  DragOver(s, CGRectMake(30, 110, 200, 60));
  NSRect box = [[s.marking valueForKey:@"_box"] rectValue], bar = [[s.marking valueForKey:@"_bar"] frame];
  [s.marking mouseDown:On(NSEventTypeLeftMouseDown, NSMinX(bar) + 2, NSMidY(bar), s)];
  [s.marking mouseDragged:On(NSEventTypeLeftMouseDragged, 300, 500, s)];
  [s.marking mouseUp:On(NSEventTypeLeftMouseUp, 300, 500, s)];
  Expect(NSEqualRects(box, [[s.marking valueForKey:@"_box"] rectValue]), @"a click beside the note's field moves the box");
  [s.marking performSelector:@selector(finish:) withObject:nil];
  [s.marking mouseDown:On(NSEventTypeLeftMouseDown, 300, 300, s)];
  gPicture();
  gElements(Screen());
  settle();
  Expect(s.marking && [copied() isEqual:@"mine"], @"a box that is being drawn is copied");
  [server markOn:r];
  [server markOn:r];
  DragOver(s, CGRectMake(30, 110, 200, 60));
  [(SRMarkView *)s.marking performSelector:@selector(finish:) withObject:nil];
  dispatch_block_t picture = gPicture;
  [s exited:SIGABRT];
  Expect(!s.marking, @"the marking stays when the app has quit");
  [server finish:r status:SIGABRT];
  Expect([s.stateView.summary hasPrefix:@"Showcase crashed"], [@"after a crash while marking: " stringByAppendingString:s.stateView.summary ?: @"nothing"]);
  picture();
  settle();
  Expect([copied() isEqual:@"mine"], @"an app that quits while a person marks changes the clipboard");
  [server flushRecords];
}

// What tells two states apart is the second they were saved in.
static void MakeOlder(NSString *name, NSString *identifier, NSTimeInterval seconds) {
  NSString *file = [NSString pathWithComponents:@[ SRStatesOf(identifier), name, @"Info.plist" ]];
  NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:file];
  info[@"savedAt"] = [info[@"savedAt"] dateByAddingTimeInterval:-seconds];
  Expect([info writeToFile:file atomically:YES], @"a state can't be made older");
}

static void TestData(void) {
  SRServer *server = Server();
  Expect([server startListening], @"no socket");
  NSString *note = Data(@"dark");
  SRRequest *r = Run(server, NO, @"dark");
  NSDictionary *reset = @{ @"do": @"reset" };

  NSDictionary *reply = [server saveState:@"signed-in" of:r.identifier profile:@"dark"];
  Expect([reply[@"name"] isEqual:@"signed-in"], reply.description);
  MakeOlder(@"signed-in", r.identifier, 60);
  NSDictionary *restore = @{ @"do": @"restore", @"state": @"signed-in" };

  NSDictionary *none = @{ @"ends": @[ r.launchID ] };
  void (^nothing)(NSString *) = ^(NSString *when) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    Expect(!gStarted, [NSString stringWithFormat:@"the data goes, or something starts, %@: %@", when, gStarted]);
    gStarted = nil;
  };
  for (NSDictionary *change in @[ reset, restore, @{ @"do": @"save" }, @{ @"do": @"delete", @"state": @"signed-in" }, @{ @"do": @"forget", @"item": @{} } ]) {
    [server changeData:change of:r];
    Expect(Quiet(), @"one can change data while looking");
  }
  nothing(@"while looking");

  [r.session takeOver:nil];
  [r.session setValue:@YES forKey:@"_terminated"];
  [server changeData:reset of:r];
  Expect(Quiet(), @"one can change data while the app is ending for a change");
  [r.session setValue:@NO forKey:@"_terminated"];
  [server changeData:reset of:r];
  Expect(Asks(@"Delete the data of Notes in dark?") && [gSheet.informativeText containsString:@"This run will end: Notes.app (an agent’s)."], [@"the question: " stringByAppendingString:gSheet.informativeText ?: @"none"]);
  Answer(@"Cancel");
  nothing(@"after Cancel");

  [server changeData:reset of:r];
  Asks(@"Delete");
  [r.session giveBack:nil];
  Answer(@"Delete Data");
  nothing(@"though the person has given the run back");
  [r.session takeOver:nil];

  [server changeData:reset of:r];
  Asks(@"Delete");
  SRRequest *other = Run(server, NO, @"dark");
  Answer(@"Delete Data");
  Expect([gStarted[0][@"data"] isEqual:none] && [gStarted[1] isEqual:r], [NSString stringWithFormat:@"a run that started meanwhile may end: %@", gStarted]);
  [other didExit:0];
  [server->_runs move:other to:SRRunEnded];
  gStarted = nil;

  gRefusal = @"no";
  [server changeData:reset of:r];
  Asks(@"Delete");
  Answer(@"Delete Data");
  Expect(!r.session.stateView && Asks(@"Nothing was changed"), @"a run that goes on after all looks as if it had ended");
  gStarted = nil;
  gRefusal = nil;
  Answer(@"OK");

  [server changeData:restore of:r];
  Expect(Asks(@"Replace the data of Notes in dark?") && [gSheet.informativeText containsString:@"The state “signed-in” from dark, saved"], @"the question before a restore");
  [server saveState:@"signed-in" of:r.identifier profile:@"dark"];
  Answer(@"Replace Data");
  nothing(@"with a state that is another by now");
  Expect(Asks(@"Replace the data of Notes in dark?"), @"nobody asks about the state as it is now");
  Answer(@"Run in a New Profile");
  Expect([gStarted[0][@"data"][@"state"] isEqual:@"signed-in"] && [gStarted[0][@"profile"] isEqual:@"Profile 2"] && [gStarted[0][@"owner"] isEqual:SR_OWN] && !gStarted[0][@"headless"] && gStarted[1] == NSNull.null,
         [NSString stringWithFormat:@"a new profile: %@", gStarted]);
  gStarted = nil;

  [server changeData:restore of:r];
  Asks(@"Replace");
  [server deleteState:@"signed-in" of:r.identifier];
  Answer(@"Replace Data");
  Expect([gStarted[0][@"data"][@"state"] isEqual:@"signed-in"], @"a state that is gone becomes none");
  gStarted = nil;

  [server saveState:@"clean" of:r.identifier profile:@"dark"];
  MakeOlder(@"clean", r.identifier, 60);
  NSDictionary *first = SRStateNamed(@"clean", r.identifier);
  void (^name)(NSString *) = ^(NSString *name) {
    [server changeData:@{ @"do": @"save" } of:r];
    Asks(@"Save the data");
    ((NSTextField *)gSheet.accessoryView).stringValue = name;
    Answer(@"Save");
  };
  name(@"clean");
  Expect(Asks(@"Replace the state “clean”?") && [gSheet.informativeText containsString:@"from dark"], @"a state is replaced unasked");
  Answer(@"Cancel");
  Expect([SRStateNamed(@"clean", r.identifier) isEqual:first], @"Cancel replaces it");
  name(@"clean");
  Asks(@"Replace");
  [server saveState:@"clean" of:r.identifier profile:@"dark"];
  MakeOlder(@"clean", r.identifier, 30);
  NSDictionary *second = SRStateNamed(@"clean", r.identifier);
  Answer(@"Replace");
  Expect(Asks(@"Replace the state “clean”?") && [SRStateNamed(@"clean", r.identifier) isEqual:second], @"a state that somebody has saved meanwhile is replaced");
  Answer(@"Replace");
  Expect(![SRStateNamed(@"clean", r.identifier) isEqual:second], @"it isn't replaced");
  name(@"../up");
  Expect(Asks(@"Nothing was saved"), @"a name that is no name");
  Answer(@"OK");

  [server changeData:reset of:r];
  Asks(@"Delete");
  SRSession *window = r.session;
  [server finish:r status:SIGKILL];
  Expect(r.endedSession == window, @"a killed app takes its window along");
  Answer(@"Delete Data");
  Expect([gStarted[0][@"data"] isEqual:none] && [gStarted[1] isEqual:r], @"a run that has ended while the question was open");
  gStarted = nil;

  [server changeData:reset of:r];
  Asks(@"Delete");
  SRRequest *next = Run(server, NO, @"light");
  next.replaces = r;
  [next.session setValue:@NO forKey:@"windowOpen"];
  [server finish:next status:SIGKILL];
  Expect(next.endedSession == window && !r.endedSession, @"the next run doesn't get the window");
  Answer(@"Delete Data");
  nothing(@"though the window is a later run's");
  [server changeData:reset of:next];
  Expect(Quiet() && [gStarted[0][@"data"] isEqual:@{ @"ends": @[] }], @"a profile without data needs no question");
  gStarted = nil;

  int silent = socket(AF_UNIX, SOCK_STREAM, 0);
  struct sockaddr_un at;
  NSString *path = [@(getenv("SKYROOM_DATA")) stringByAppendingPathComponent:@"silent"];
  Expect(!skyroomd_socket_addr(path.fileSystemRepresentation, &at) && !bind(silent, (struct sockaddr *)&at, sizeof at) && !listen(silent, 8), @"no silent socket");
  for (NSString *asked in @[ path, @"" ]) {
    SRDataQuestion *question = [SRDataQuestion new];
    question.identifier = @"dev.test.notes";
    question.name = @"Notes";
    question.profile = @"dark";
    question.socket = asked.length ? asked : nil;
    __block NSInteger answer = -1;
    [question askOn:window.window then:^(SRDataAnswer chosen) {
      answer = chosen;
    }];
    if (asked.length) {
      Expect(Asks(@"Nothing was changed"), [NSString stringWithFormat:@"without knowing which runs end it says %@", gSheet.messageText]);
      Answer(@"OK");
      Expect(answer == SRDataCancel, @"the data goes though nobody knows which runs end");
    } else {
      Expect(Asks(@"Delete the data of Notes in dark?") && ![gSheet.informativeText containsString:@"will end"], @"without a SkyRoom there is no question");
      Answer(@"Cancel");
    }
  }
  close(silent);

  next.profile = @"dark";
  [server changeData:reset of:next];
  Asks(@"Delete");
  [window closeWindow];
  Answer(@"Delete Data");
  nothing(@"though the window has been closed");
  Expect([NSFileManager.defaultManager fileExistsAtPath:note], @"the data is gone");
  [server flushRecords];
}

static void TestKeychain(void) {
  NSString *file = [[SREnvironment sharedDirectoryForIdentifier:@"dev.test.notes" profile:nil] stringByAppendingPathComponent:@SRKC_FILE];
  Expect([SRKeychainItemsOf(@"dev.test.notes", nil) isEqual:@[]] && ![NSFileManager.defaultManager fileExistsAtPath:file.stringByDeletingLastPathComponent], @"looking makes files");
  NSDictionary * (^password)(NSString *, NSString *) = ^(NSString *uuid, NSString *creator) {
    return @{ @"class": @"genp", @"uuid": uuid, @"creator": creator, @"attributes": @{ @"acct": @"anna@example.com", @"svce": @"sync" }, @"value": @"SECRET" };
  };
  srkc_transact(file, YES, ^BOOL(NSMutableArray *items) {
    [items addObjectsFromArray:@[ password(@"mine", @"dev.test.notes"), password(@"other", @"dev.test.other"),
                                  @{ @"class": @"keys", @"uuid": @"key", @"creator": @"dev.test.notes", @"attributes": @{ @"kcls": @"1", @"labl": @"signing" }, @"value": [NSMutableData dataWithLength:97] } ]];
    return YES;
  });
  SRServer *server = Server();
  SRRequest *r = Run(server, YES, nil);
  Data(nil);
  [server toggle:SRTabData of:r];
  SRDataView *view = (SRDataView *)r.session.inspector.tabs[SRTabData];
  NSString * (^texts)(void) = ^{
    NSMutableArray *found = [NSMutableArray array], *views = [NSMutableArray arrayWithObject:view];
    for (NSUInteger i = 0; i < views.count; i++) {
      [found addObject:[views[i] isKindOfClass:NSTextField.class] ? [views[i] stringValue] : @""];
      [found addObject:[views[i] toolTip] ?: @""];
      [views addObjectsFromArray:[views[i] subviews]];
    }
    return [found componentsJoinedByString:@"\n"];
  };
  WaitFor(^BOOL {
    return [texts() containsString:@"signing"];
  });
  NSString *shown = texts();
  Expect([shown containsString:@"Private key  97 bytes"] && [shown containsString:@"Password  •••••"] && [shown containsString:@"shared with other apps"], [@"the keychain items:\n" stringByAppendingString:shown]);
  Expect(![shown containsString:@"SECRET"], @"a password is shown unasked");
  [r.session.inspector layoutIfNeeded];
  Expect(NSHeight(view.enclosingScrollView.contentView.frame) >= NSHeight(view.frame), @"the panel stays too low for what the tab shows");
  Expect([[view valueForKeyPath:@"_shownFacts.items"] count] == 2, @"another app's item");
  [view performSelector:@selector(toggle:) withObject:@"mine"];
  WaitFor(^BOOL {
    return [texts() containsString:@"SECRET"];
  });
  Expect([texts() containsString:@"SECRET"], @"Show Password doesn't");
  view.shown = NO;
  view.shown = YES;
  WaitFor(^BOOL {
    return ![texts() containsString:@"SECRET"];
  });
  Expect(![texts() containsString:@"SECRET"], @"a password still shows when one comes back");
  srkc_transact(file, YES, ^BOOL(NSMutableArray *items) {
    for (NSString *account in @[ @"one", @"two" ]) {
      NSMutableDictionary *item = [password(@"", @"dev.test.notes") mutableCopy];
      item[@"uuid"] = nil;
      item[@"value"] = account;
      [items addObject:item];
    }
    return YES;
  });
  NSArray *anonymous = [SRKeychainItemsOf(@"dev.test.notes", nil) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"uuid == nil"]];
  [server changeData:@{ @"do": @"forget", @"item": anonymous[0] } of:r];
  Asks(@"Delete");
  Answer(@"Delete");
  Expect([[SRKeychainItemsOf(@"dev.test.notes", nil) valueForKey:@"value"] containsObject:@"two"] && SRKeychainItemsOf(@"dev.test.notes", nil).count == 3, @"another item without an ID goes along");
  [server changeData:@{ @"do": @"forget", @"item": anonymous[1] } of:r];
  Asks(@"Delete");
  Answer(@"Delete");
  [server changeData:@{ @"do": @"forget", @"item": SRKeychainItemsOf(@"dev.test.notes", nil).firstObject } of:r];
  Expect(Asks(@"Delete the password “anna@example.com, sync”?") && ![gSheet.informativeText containsString:@"SECRET"], @"the question before an item goes");
  Answer(@"Delete");
  Expect([[SRKeychainItemsOf(@"dev.test.notes", nil) valueForKey:@"uuid"] isEqual:@[ @"key" ]] && [SRKeychainItemsOf(@"dev.test.other", nil) count] == 1, @"the wrong item goes");
  [@"no list" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [view refresh];
  WaitFor(^BOOL {
    return [texts() containsString:@"can’t be read"];
  });
  Expect([texts() containsString:@"can’t be read"], @"a damaged keychain file isn't told");
  [server changeData:@{ @"do": @"reset" } of:r];
  Expect(Asks(@"Nothing was changed") && [gSheet.informativeText containsString:@"keychain"], [@"what a damaged keychain file has isn't known, but it asks " stringByAppendingString:gSheet.informativeText ?: @""]);
  Answer(@"OK");
  [NSFileManager.defaultManager removeItemAtPath:file error:nil];

  Method path = class_getClassMethod(SREnvironment.class, @selector(containerPathForIdentifier:profile:));
  IMP quick = method_getImplementation(path), slow = imp_implementationWithBlock(^(Class environment, NSString *identifier, NSString *profile) {
    if (!NSThread.isMainThread) {
      [NSThread sleepForTimeInterval:1.3];   // twice for each look
    }
    return ((NSString * (*)(Class, SEL, NSString *, NSString *))quick)(environment, @selector(containerPathForIdentifier:profile:), identifier, profile);
  });
  method_setImplementation(path, slow);
  [view refresh];
  WaitFor(^BOOL {
    return [texts() containsString:@"No items."];
  });
  Expect([texts() containsString:@"No items."], @"the tab doesn't fill when a look at the disk outlasts its timer");
  method_setImplementation(path, quick);
  r.session.inspector = nil;
  [r.session closeWindow];
}

// ---------------------------------------------------------------- the interface it opens
@interface SRServer (Shows)
- (void)showSettings:(id)s;
@end
static void TestInterface(NSString *dir) {
  NSString *published = [dir stringByAppendingPathComponent:@".local/share/skyroom/current/SkyRoom.app"], *program = [published stringByAppendingPathComponent:@"Contents/MacOS/SkyRoom"];
  setenv("SKYROOM_PUBLISH_HOME", dir.UTF8String, 1);
  __block NSString *own = @"/checkout/build/SkyRoom.app";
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
  [NSFileManager.defaultManager createDirectoryAtPath:program.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [NSFileManager.defaultManager createFileAtPath:program contents:nil attributes:@{ NSFilePosixPermissions: @0755 }];
  [[SRServer new] showSettings:nil];
  Expect([opened isEqual:@[ @"-n", own, @"--args", @"--settings" ]], @"a run's window opens another SkyRoom than its own, such as the published one");
  Expect([environment isEqual:@{ @"SKYROOM_PUBLISH_HOME": dir }], @"the SkyRoom it opens gets none of the server's variables");

  NSString *agent = [dir stringByAppendingFormat:@"/Library/LaunchAgents/%@.plist", SRAppID()];
  NSString * (^starts)(void) = ^{
    return [[NSDictionary dictionaryWithContentsOfFile:agent][@"ProgramArguments"] firstObject];
  };
  own = @"/Applications/SkyRoom.app";
  SRLoginItem.on = YES;
  own = @"/checkout/build/release/SkyRoom.app";
  [SRLoginItem update];
  Expect([starts() isEqual:@"/Applications/SkyRoom.app/Contents/MacOS/SkyRoom"], @"a build for tools/publish takes over the login item");
  own = @"/elsewhere/SkyRoom.app";
  [SRLoginItem update];
  Expect([starts() isEqual:@"/elsewhere/SkyRoom.app/Contents/MacOS/SkyRoom"], @"the login item starts a SkyRoom that has moved");
  method_setImplementation(path, realPath);
  method_setImplementation(open, realOpen);
}

// ---------------------------------------------------------------- pictures
static void Draw(NSString *dir) {
  Answering();
  NSView * (^crash)(void) = ^{
    return [[SRStateView alloc] initWithImage:[NSImage imageWithSystemSymbolName:@"xmark.octagon.fill" accessibilityDescription:nil] title:@"Showcase crashed" text:@"Fatal error: Index out of range"
                                         code:@"FeedStore.swift:88" buttons:@[ SRBlockButton(@"Relaunch", ^{}), SRBlockButton(@"Copy for Agent", ^{}), SRBlockButton(@"Report", ^{}) ] card:YES];
  };
  NSView * (^start)(void) = ^{
    return [[SRStateView alloc] initWithImage:[NSImage imageNamed:NSImageNameApplicationIcon] title:@"Starting Showcase…" text:@"It hasn’t shown anything yet." code:nil
                                      buttons:@[ SRBlockButton(@"Quit", ^{}) ] card:NO];
  };
  NSDictionary *plain = @{ @"settings": @{}, @"state": @"foreground", @"privacy": @{ @"camera": @"not asked", @"photos": @"not asked" } };
  NSDictionary *changed = @{ @"settings": @{ @"appearance": @"dark", @"text-size": @"extra-extra-large", @"animations": @"0.1", @"bold-text": @"on", @"springboard": @"on" }, @"state": @"background",
                             @"privacy": @{ @"camera": @"denied", @"photos": @"allowed" }, @"location": @{ @"latitude": @50.0875, @"longitude": @14.4213 }, @"next": [NSDate dateWithTimeIntervalSince1970:1769851800] };
  for (NSString *look in @[ @"light", @"dark" ]) {
    NSApp.appearance = [NSAppearance appearanceNamed:[look isEqual:@"dark"] ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    int i = 0;
    for (NSArray *c in @[ @[ @"looking", @(SRControlLooking), @1 ], @[ @"taken", @(SRControlTaken), @1 ], @[ @"plain", @(SRControlPlain), @1 ], @[ @"narrow", @(SRControlTaken), @0.45 ],
                          @[ @"crashed", @(SRControlPlain), @1, crash ], @[ @"crashed-narrow", @(SRControlPlain), @0.45, crash ], @[ @"starting", @(SRControlPlain), @1, start ] ]) {
      SRSession *s = Session(YES);
      SRMirrorWindow *w = (SRMirrorWindow *)s.window;
      [s setFrameName:@"Showcase" place:@"skyroom, feature/run-window · list-dark"];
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
    SRServer *marks = [SRServer new];
    SRRequest *marked = [SRRequest new];
    marked.session = Session(YES);
    [marked.session setValue:@YES forKey:@"ready"];
    [marked.session setValue:[NSValue valueWithSize:NSMakeSize(402, 874)] forKey:@"contentSize"];
    [marked.session setFrameName:@"Showcase" place:@"skyroom, main"];
    [marks markOn:marked];
    gPicture();
    gElements(Screen());
    WaitFor(^BOOL {
      return [(SRMarkView *)marked.session.marking picture] && [(SRMarkView *)marked.session.marking elements];
    });
    DragOver(marked.session, CGRectMake(30, 110, 200, 60));
    NSView *frame = marked.session.window.contentView;
    [marked.session.window layoutIfNeeded];
    NSBitmapImageRep *shown = [frame bitmapImageRepForCachingDisplayInRect:frame.bounds];
    [frame cacheDisplayInRect:frame.bounds toBitmapImageRep:shown];
    [[shown representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[dir stringByAppendingFormat:@"/%@-marking.png", look] atomically:YES];
    void (^draw)(SRInspector *, NSString *) = ^(SRInspector *panel, NSString *name) {
      SRInspectorTabView *tab = panel.tabs[(NSUInteger)panel.shows];
      [panel setContentSize:NSMakeSize(320, tab.scrolls ? 760 : tab.fittingSize.height + 90)];
      [panel layoutIfNeeded];
      NSView *view = panel.contentView;
      NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
      [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
      [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[dir stringByAppendingFormat:@"/%@-%@.png", look, name] atomically:YES];
    };
    for (NSArray *c in @[ @[ @"conditions", plain ], @[ @"conditions-turned", @{ @"settings": @{ @"orientation": @"landscape-left" }, @"stays": @"portrait", @"state": @"foreground" } ], @[ @"conditions-changed", changed ], @[ @"conditions-looking", changed, @"An agent uses it. You can look, or take over to change something." ],
                          @[ @"conditions-watch", @{ @"state": @"foreground" } ] ]) {
      SRConditionsView *view = [SRConditionsView new];
      SRInspector *panel = [[SRInspector alloc] initWithTabs:@[ view, [SRLayersView new], [SRDataView new], [SRLogView new] ]];
      panel.shows = SRTabConditions;
      [view show:c[1] languages:@[ @"en", @"cs" ] enabled:c.count == 2];
      [panel say:c.count > 2 ? c[2] : nil looking:c.count > 2];
      draw(panel, c[0]);
    }
    Data(nil);
    SRServer *server = [SRServer new];
    [server saveState:@"signed-in" of:@"dev.test.notes" profile:nil];
    [server saveState:@"a state with a name that is much longer than its row" of:@"dev.test.notes" profile:nil];
    NSString *log = [dir stringByAppendingString:@"/app.txt"];
    [@"10:24:01 started\n10:24:05 GET /shows 200\n10:24:06 the image cache is full, so the oldest pictures go before the next ones come\n" writeToFile:log atomically:NO encoding:NSUTF8StringEncoding error:nil];
    for (NSArray *c in @[ @[ @"layers", @(SRTabLayers), @YES ], @[ @"layers-looking", @(SRTabLayers), @NO ], @[ @"data", @(SRTabData), @YES ], @[ @"data-looking", @(SRTabData), @NO ], @[ @"log", @(SRTabLog), @YES ] ]) {
      SRLayersView *layers = [SRLayersView new];
      SRDataView *data = [SRDataView new];
      SRLogView *output = [SRLogView new];
      BOOL may = [c[2] boolValue];
      SRInspector *panel = [[SRInspector alloc] initWithTabs:@[ [SRConditionsView new], layers, data, output ]];
      panel.shows = [c[1] integerValue];
      [panel say:may ? nil : @"An agent uses it. You can look, or take over to change something." looking:!may];
      Layered *app = [Layered new];
      app.inControl = may;
      panel.tabs[(NSUInteger)panel.shows].shown = YES;
      if (panel.shows == SRTabLayers) {
        [layers show:(SRSession *)app];
        [app draws];
        [[layers valueForKey:@"_tree"] performSelector:@selector(reloadNow)];
        ((void (*)(id, SEL, NSNumber *, NSValue *))objc_msgSend)(layers, @selector(select:at:), @4, nil);
      }
      [data show:@"dev.test.notes" name:@"Notes" profile:nil enabled:may];
      [output show:log why:nil];
      WaitFor(^BOOL {
        return panel.shows != SRTabData || [data valueForKey:@"_shownFacts"];
      });
      draw(panel, c[0]);
    }
  }
}

int main(int argc, char **argv) {
  @autoreleasepool {
    char own[] = "/tmp/skyroom-windowtest-XXXXXX";
    if (!mkdtemp(own)) {
      perror(own);
      return 1;
    }
    NSString *dir = @(own);
    setenv("SKYROOMD_LOG", [dir stringByAppendingString:@"/skyroomd.log"].UTF8String, 1);
    setenv("SKYROOMD_SOCKET", [dir stringByAppendingString:@"/s.sock"].UTF8String, 1);
    setenv("SKYROOM_DATA", [dir stringByAppendingString:@"/data"].UTF8String, 1);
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
      TestRows();
      TestInspector();
      Sheets();
      TestTabs();
      TestLog(dir);
      TestLayers();
      TestPicking();
      TestData();
      TestKeychain();
      TestMarking();
      [gApps terminate];
    }
    [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  }
  return failures ? 1 : 0;
}
