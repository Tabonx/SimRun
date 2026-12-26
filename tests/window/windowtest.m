// windowtest.m — a run's window without showing it: who may use the app through it, what tells runs apart, and what Copy for Agent
// leaves out, its inspector, and which SimRun its menus open. `windowtest draw <dir>` draws it in its states, light and dark.
#import <Cocoa/Cocoa.h>
#import "crash/foragent.h"
#import "hub/hub.h"
#import "inspector/conditionrows.h"
#import "inspector/conditions.h"
#import "inspector/inspector.h"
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
  NSDictionary *conditions = @{ @"settings": @{ @"appearance": @"dark", @"operator-name": @"O'Two $HOME" }, @"location": @{ @"latitude": @-33.8688, @"longitude": @151.2093 },
                                @"privacy": @{ @"camera": @"denied", @"photos": @"not asked", @"location": @"allowed" }, @"date": [NSDate dateWithTimeIntervalSince1970:1769851800] };
  NSString *text = SRRunForAgent(run, request, conditions, @"/tmp/s.sock");
  for (NSString *has in @[ @"Index out of range", @"Feed.swift:88", @"/r/S.ips", @"/x/Showcase.app", @"branch main", @"dark", @"iPhone 17, iOS 27.3", @"-mock --token=… -key … …", @"API, TOKEN",
                           @"SIMRUND_SOCKET='/tmp/s.sock' simrun relaunch ID-1",
                           @"simrun set a.b -p dark appearance=dark 'operator-name=O'\\''Two $HOME'\n", @"simrun location a.b -p dark set -33.8688,151.2093   # for all apps of this SimRun",
                           @"simrun privacy a.b -p dark revoke camera   # kept in this profile", @"simrun privacy a.b -p dark grant location   # kept, for all profiles", @"--date 2026-01-31T09:30:00Z" ]) {
    Expect([text containsString:has], [@"Copy for Agent leaves out " stringByAppendingString:has]);
  }
  Expect(![text containsString:@"photos"] && ![text containsString:@"simrun show"], [@"Copy for Agent has a command for nothing:\n" stringByAppendingString:text]);
  Expect(![text containsString:@"SECRET"] && ![text containsString:@"INHERITED"], [@"Copy for Agent tells a secret:\n" stringByAppendingString:text]);
  text = SRRunForAgent(@{ @"title": @"bare", @"executable": @"/x/bare", @"launchID": @"ID-2", @"crashed": @YES, @"exit": @{ @"reason": @"crashed (SIGKILL)" } }, @{ @"argv": @[ @"/x/bare" ] }, @{}, nil);
  Expect([text containsString:@"macOS wrote none"] && ![text containsString:@"null"], [@"after a crash without a report:\n" stringByAppendingString:text]);
  text = SRRunForAgent(@{ @"title": @"Showcase", @"launchID": @"ID-3" }, @{ @"argv": @[ @"/x/Showcase.app" ] }, @{ @"settings": @{} }, nil);
  Expect([text containsString:@"\nsimrun show ID-3"] && ![text containsString:@"rash"] && ![text containsString:@"simrun set"], [@"for a live run:\n" stringByAppendingString:text]);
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
  Expect(!Row(@{}, @"Appearance") && [Row(@{}, @"Permissions")[@"value"] isEqual:@"Not known"], @"an app that has told nothing");
  Expect([Row(@{ @"privacy": @{ @"location": @"allowed", @"location-always": @"only while in use" } }, @"Permissions")[@"value"] isEqual:@"1 allowed"], @"one permission counts twice");
  Expect(!SRConditionStep(@"larger", settings) && !SRConditionStep(@"smaller", @{ @"text-size": @"extra-small" }), @"text beyond the last size");
  Expect([SRConditionStep(@"right", @{ @"orientation": @"landscape-left" }) isEqual:@{ @"set": @{ @"orientation": @"default" } }], @"turned back");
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
  r.request = @{ @"argv": @[ @"/x/Showcase.app" ], @"owner": @"claude", @"env": @[ @"CLOCK_DATE=5", @"SIMRUN_SETTINGS=keyboard=software", @"PATH=/bin" ], @"variables": @{ @"TOKEN": @"1", @"SIMRUN_SETTINGS": @"appearance=dark" } };
  r.env = @[ @"CLOCK_DATE=5" ];
  r.title = @"Showcase";
  SRSession *s = r.session = Session(NO);
  [s setValue:@YES forKey:@"_takesScripts"];
  [[server valueForKey:@"_active"] addObject:r];
  NSMutableDictionary *same = [[server requestAgain:r] mutableCopy];
  same[@"asLaunched"] = nil;
  Expect([same isEqual:r.request], @"started again otherwise, though it has told nothing");
  Tell(s, @{ @"settings": @{ @"bold-text": @"on" }, @"state": @"foreground" });
  [server toggleInspectorOf:r];
  NSView *view = s.inspector.view;
  Expect([server requestForWindow:s.inspector] == r, @"the inspector's keys aren't its window's");
  NSArray *may = [Enabled(view) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT (SELF IN %@)", @[ @"Orientation", @"Language", @"Keyboard", @"Accessibility", @"Location", @"App’s date", @"Time zone", @"Status bar" ]]];
  Expect([may isEqual:(@[ @"Take Over", @"Copy for Agent" ])], [@"while looking one can use " stringByAppendingString:[may componentsJoinedByString:@", "]]);
  [server apply:@{ @"date": [NSDate date] } to:r];
  Expect(!r.nextDate, @"a change while looking");
  [server apply:@{ @"do": @"takeover" } to:r];
  [server controlChanged:[NSNotification notificationWithName:SRSessionControlDidChangeNotification object:s]];
  Expect([Enabled(view) containsObject:@"Reset Run"], @"in control one can't use everything");
  [server apply:@{ @"date": NSNull.null } to:r];
  Expect([Enabled(view) containsObject:@"Relaunch Now"], @"no relaunch for a new date");
  NSDictionary *again = [server requestAgain:r];
  Expect([again[@"env"] isEqual:@[ @"PATH=/bin" ]] && [again[@"variables"] isEqual:(@{ @"TOKEN": @"1", @"SIMRUN_SETTINGS": @"bold-text=on" })], [@"started again with " stringByAppendingString:again.description]);
  NSDictionary *first = r.request;
  r.request = again;
  r.request = [server requestAgain:r];
  Expect([[server requestAsLaunched:r] isEqual:first], @"simrun relaunch starts it as a person has changed it");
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
  NSDictionary *plain = @{ @"settings": @{}, @"state": @"foreground", @"privacy": @{ @"camera": @"not asked", @"photos": @"not asked" } };
  NSDictionary *changed = @{ @"settings": @{ @"appearance": @"dark", @"text-size": @"extra-extra-large", @"bold-text": @"on", @"springboard": @"on" }, @"state": @"background",
                             @"privacy": @{ @"camera": @"denied", @"photos": @"allowed" }, @"location": @{ @"latitude": @50.0875, @"longitude": @14.4213 }, @"next": [NSDate dateWithTimeIntervalSince1970:1769851800] };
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
    for (NSArray *c in @[ @[ @"conditions", plain ], @[ @"conditions-changed", changed ], @[ @"conditions-looking", changed, @"An agent uses it. You can look, or take over to change something." ],
                          @[ @"conditions-watch", @{ @"state": @"foreground" } ] ]) {
      SRConditionsView *view = [SRConditionsView new];
      [view show:c[1] languages:@[ @"en", @"cs" ] why:c.count > 2 ? c[2] : nil looking:c.count > 2];
      SRInspector *panel = [[SRInspector alloc] initWithView:view title:@"Conditions"];
      [panel setContentSize:NSMakeSize(320, view.fittingSize.height)];
      [panel layoutIfNeeded];
      NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
      [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
      [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[dir stringByAppendingFormat:@"/%@-%@.png", look, c[0]] atomically:YES];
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
      TestRows();
      TestInspector();
    }
    [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  }
  return failures ? 1 : 0;
}
