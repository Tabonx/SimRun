// menus.m — SimRun's menu bar (server.h).
#import "server.h"

@implementation SRServer (Menus)
- (void)buildMenus {
  NSMenu *bar = [NSMenu new];
  NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"SimRun"];
  [appMenu addItemWithTitle:@"About SimRun" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
  [appMenu addItem:NSMenuItem.separatorItem];
  [appMenu addItemWithTitle:@"Settings…" action:@selector(showSettings:) keyEquivalent:@","].target = self;
  [appMenu addItem:NSMenuItem.separatorItem];
  [appMenu addItemWithTitle:@"Hide SimRun" action:@selector(hide:) keyEquivalent:@"h"];
  NSMenuItem *ho = [appMenu addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"];
  ho.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
  [appMenu addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];

  NSMenu *file = [[NSMenu alloc] initWithTitle:@"File"];
  [file addItemWithTitle:@"Add App…" action:@selector(addApp:) keyEquivalent:@"o"].target = self;
  [file addItemWithTitle:@"Add Xcode Simulator Builds" action:@selector(addXcodeBuilds:) keyEquivalent:@""].target = self;
  [file addItem:NSMenuItem.separatorItem];
  [file addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];

  NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edit"];   // in app windows, SRView sends these to the app
  [edit addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
  [edit addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];   // ⇧⌘Z
  [edit addItem:NSMenuItem.separatorItem];
  [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
  [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
  [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
  [edit addItemWithTitle:@"Delete" action:@selector(delete:) keyEquivalent:@""];
  [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];

  NSMenu *appCmds = [[NSMenu alloc] initWithTitle:@"App"];
  [self addItem:@"Take Over" action:@selector(changeControl:) key:@"" to:appCmds];
  [appCmds addItem:NSMenuItem.separatorItem];
  [appCmds addItemWithTitle:@"Relaunch" action:@selector(relaunchFrontApp:) keyEquivalent:@"r"].target = self;
  NSMenuItem *with = [appCmds addItemWithTitle:@"Relaunch With…" action:@selector(relaunchFrontAppWith:) keyEquivalent:@"r"];
  with.target = self;
  with.alternate = YES;
  with.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
  _quitAppItem = [appCmds addItemWithTitle:@"Quit App" action:@selector(quitFrontApp:) keyEquivalent:@""];
  _quitAppItem.target = self;
  [appCmds addItem:NSMenuItem.separatorItem];
  [self addConditionsTo:appCmds];
  [self addItem:@"Copy Screenshot" action:@selector(copyScreenshot:) key:@"s" to:appCmds];
  [self addItem:@"Save Screenshot…" action:@selector(saveScreenshot:) key:@"" to:appCmds];
  [self addItem:@"Use the Mac’s Clipboard" action:@selector(toggleMacClipboard:) key:@"" to:appCmds];
  [appCmds addItem:NSMenuItem.separatorItem];
  [self addItem:@"Copy for Agent" action:@selector(copyForAgent:) key:@"" to:appCmds];
  [self addItem:@"Open Crash Report" action:@selector(openReport:) key:@"" to:appCmds];
  [self addItem:@"Show Log" action:@selector(showFrontAppLog:) key:@"l" to:appCmds];
  [self addItem:@"Show Keychain Items" action:@selector(showFrontAppKeychain:) key:@"" to:appCmds];
  [self addItem:@"Show Layers" action:@selector(showFrontAppLayers:) key:@"y" to:appCmds];

  NSMenu *view = [[NSMenu alloc] initWithTitle:@"View"];
  [self addItem:@"Show Inspector" action:@selector(toggleInspector:) key:@"i" to:view];
  [self addItem:@"Show Conditions" action:@selector(showConditions:) key:@"k" to:view];
  [view addItem:NSMenuItem.separatorItem];
  [self addItem:@"Hide Frame" action:@selector(toggleFrame:) key:@"" to:view];

  NSMenu *win = [[NSMenu alloc] initWithTitle:@"Window"];
  [win addItemWithTitle:@"Launcher" action:@selector(showLauncher:) keyEquivalent:@"0"].target = self;
  [self addItem:@"Show All Runs" action:@selector(showAllRuns:) key:@"o" to:win];
  [win addItemWithTitle:@"Keychain" action:@selector(showKeychain:) keyEquivalent:@"K"].target = self;   // ⇧⌘K
  [win addItem:NSMenuItem.separatorItem];
  [win addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
  [win addItemWithTitle:@"Bring All to Front" action:@selector(arrangeInFront:) keyEquivalent:@""];

  for (NSMenu *m in @[ appMenu, file, edit, view, appCmds, win ]) {
    NSMenuItem *it = [NSMenuItem new];
    it.submenu = m;
    [bar addItem:it];
  }
  NSApp.mainMenu = bar;
  NSApp.windowsMenu = win;
  for (NSNotificationName n in @[ NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification ]) {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyWindowChanged:) name:n object:nil];
  }
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateDockIcon) name:NSWindowDidChangeOcclusionStateNotification object:nil];
}

- (void)addItem:(NSString *)title action:(SEL)action key:(NSString *)letter to:(NSMenu *)menu {
  NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:letter];
  item.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
  item.target = self;
}

// ⌘Q quits the app whose window is key, and nothing else here: SimRun itself goes on whatever a person quits.
- (void)keyWindowChanged:(NSNotification *)n {
  // on resign, NSApp.keyWindow can still be the resigning window
  [self updateQuitItem:[n.name isEqualToString:NSWindowDidBecomeKeyNotification] ? n.object : nil];
  dispatch_async(dispatch_get_main_queue(), ^{   // a window becomes key before it is in front
    [self updateDockIcon];
    [self refreshInspectors];
  });
}
- (void)updateQuitItem:(NSWindow *)key {
  SRRequest *r = [self requestForWindow:key];
  _quitAppItem.title = r.session ? [NSString stringWithFormat:@"Quit %@", r.session.title] : r ? @"Close Window" : @"Quit App";
  _quitAppItem.keyEquivalent = r ? @"q" : @"";
}

// The Dock shows an icon as it is, while the system's own have a margin. It forgets one that is set before SimRun is in it.
static NSImage *DockIcon(NSString *appPath) {
  NSImage *icon = [SRAppInfo infoWithPath:appPath].icon;
  return !icon ? nil : [NSImage imageWithSize:NSMakeSize(1024, 1024) flipped:NO drawingHandler:^BOOL(NSRect r) {
    [icon drawInRect:NSInsetRect(r, 100, 100)];
    return YES;
  }];
}
- (void)updateDockIcon {
  NSString *path = nil;
  if (NSApp.activationPolicy == NSApplicationActivationPolicyRegular) {
    NSArray<NSWindow *> *open = self.openWindows;   // the ordered ones include those of apps without a window
    for (NSWindow *w in NSApp.orderedWindows) {
      path = path ?: ([open containsObject:w] ? [self requestForWindow:w].appPath : nil);
    }
  }
  if (path != _dockIcon && ![path isEqualToString:_dockIcon]) {
    _dockIcon = path;
    NSApp.applicationIconImage = path ? DockIcon(path) : nil;
  }
}
- (NSMenu *)applicationDockMenu:(NSApplication *)app {
  NSMenu *menu = [NSMenu new];
  [menu addItemWithTitle:@"Show All Runs" action:@selector(showAllRuns:) keyEquivalent:@""].target = self;
  return menu;
}

- (NSArray<SRRequest *> *)requestsWithWindow {
  return [[_active arrayByAddingObjectsFromArray:_ended] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SRRequest *r, NSDictionary *b) {
    return (r.session ?: r.endedSession).windowOpen;
  }]];
}
- (SRRequest *)requestForWindow:(NSWindow *)w {
  w = w.sheetParent ?: w;
  w = [w isKindOfClass:SRInspector.class] ? w.parentWindow : w;
  for (SRRequest *r in w ? self.requestsWithWindow : @[]) {
    if ((r.session ?: r.endedSession).window == w) {
      return r;
    }
  }
  return nil;
}
- (SRRequest *)requestFor:(NSMenuItem *)item {
  NSWindow *own = [item.representedObject isKindOfClass:NSWindow.class] ? item.representedObject : nil;   // the menu's in its frame
  return [self requestForWindow:own ?: NSApp.keyWindow ?: NSApp.mainWindow];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
  SEL a = item.action;
  SRRequest *r = [self requestFor:item];
  BOOL asks = (r.session ?: r.endedSession).window.attachedSheet != nil;   // a second sheet would wait behind that one
  BOOL mayChange = !asks && (r.endedSession || r.session.inControl);
  if (a == @selector(relaunchFrontAppWith:)) {
    return r.appPath && mayChange;
  }
  if (a == @selector(relaunchFrontApp:)) {
    return mayChange;
  }
  if (a == @selector(quitFrontApp:) || a == @selector(saveScreenshot:)) {
    return r && !asks;
  }
  if (a == @selector(showFrontAppLog:) || a == @selector(copyScreenshot:)) {
    return r != nil;
  }
  if (a == @selector(changeControl:)) {
    item.title = r.session.inControl && !r.byPerson ? @"Give Back" : @"Take Over";
    return r.session && !r.byPerson;
  }
  if (a == @selector(toggleMacClipboard:)) {
    item.state = r.session && (!r.headless || r.macClipboard) ? NSControlStateValueOn : NSControlStateValueOff;
    return r.headless && r.session.inControl;
  }
  if (a == @selector(copyForAgent:)) {
    return r.session || r.crash;
  }
  if (a == @selector(toggleInspector:)) {
    item.title = (r.session ?: r.endedSession).inspector ? @"Hide Inspector" : @"Show Inspector";
    return r != nil;
  }
  if (a == @selector(showConditions:)) {
    return r != nil;
  }
  if (a == @selector(changeConditions:)) {
    return [self validateConditions:item of:r] && mayChange;
  }
  if (a == @selector(openReport:)) {
    return r.crash.details[@"report"] != nil;
  }
  if (a == @selector(toggleFrame:)) {
    item.title = [SRDefaults() boolForKey:SRFrameHidden] ? @"Show Frame" : @"Hide Frame";
    return YES;
  }
  if (a == @selector(showFrontAppLayers:)) {
    return r.session != nil;
  }
  if (a == @selector(showFrontAppKeychain:)) {
    return r.appPath != nil;
  }
  return YES;
}
- (void)addApp:(id)s {
  [_launcher addAppWithPanel];
}
- (void)addXcodeBuilds:(id)s {
  [_launcher addXcodeBuilds];
}
- (void)showLauncher:(id)s {
  [_launcher show];
}
- (void)showAllRuns:(id)s {
  SROpenInterface(@[]);
}
- (void)showSettings:(id)s {
  SROpenInterface(@[ @"--settings" ]);
}

- (NSString *)whatEndingTakes:(SRRequest *)r {
  return r.client ? @"The command that started it waits for it, and ends with it."
       : !r.byPerson && (r.session.runsScript || r.inspectors || (r.lastAsked && -r.lastAsked.timeIntervalSinceNow < kSRLeftBehind)) ? @"An agent has used it in the last 15 minutes, and what it does there next will fail." : nil;
}
// Does `block`, which ends `r`'s app, at once if that takes it from nobody, else once the person has confirmed it.
- (void)confirm:(NSString *)verb of:(SRRequest *)r then:(dispatch_block_t)block {
  NSString *why = [self whatEndingTakes:r];
  if (!r.session || !why) {
    block();
    return;
  }
  if (r.session.window.attachedSheet) {
    return;
  }
  NSAlert *al = [NSAlert new];
  al.messageText = [NSString stringWithFormat:@"%@ %@?", verb, r.title];
  al.informativeText = why;
  al.window.preventsApplicationTerminationWhenModal = NO;
  [al addButtonWithTitle:verb];
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:r.session.window completionHandler:^(NSModalResponse response) {
    if (response == NSAlertFirstButtonReturn) {
      block();
    }
  }];
}
- (void)quitRun:(SRRequest *)r {
  [r.endedSession closeWindow];
  [self confirm:@"Quit" of:r then:^{
    [r.session terminate];
  }];
}
- (void)relaunchRun:(SRRequest *)r {
  [self confirm:@"Relaunch" of:r then:^{
    [r.endedSession showState:[[SRStateView alloc] initWithImage:nil title:[NSString stringWithFormat:@"Starting %@…", r.title] text:nil code:nil buttons:@[] card:YES]];
    [self start:[self requestAgain:r] replacing:r opening:SROpeningNone];   // in the window there is
  }];
}
- (void)quitFrontApp:(id)s {
  [self quitRun:[self requestFor:s]];
}
- (void)showFrontAppLog:(id)s {
  [self showLogOf:[self requestFor:s]];
}
- (void)showLogOf:(SRRequest *)r {
  if (r.logPath) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:r.logPath]];
    return;
  }
  [r.session ?: r.endedSession showLog];
}
- (void)showKeychain:(id)s {
  [SRKeychainWindow.shared showWithFilter:nil];
}
- (void)showFrontAppLayers:(id)s {
  SRSession *session = [self requestFor:s].session;
  if (session) {
    [SRLayerWindow showForSession:session];
  }
}
- (void)showFrontAppKeychain:(id)s {
  NSString *path = [self requestFor:s].appPath;
  if (path) {
    [SRKeychainWindow.shared showWithFilter:[SRAppInfo infoWithPath:path].bundleIdentifier ?: @""];
  }
}
- (void)relaunchFrontApp:(id)s {
  [self relaunchRun:[self requestFor:s]];
}
- (void)relaunchFrontAppWith:(id)s {
  SRRequest *r = [self requestFor:s];
  if (!r.appPath) {
    return;
  }
  [_launcher showLaunchOptionsForApp:[SRAppInfo infoWithPath:r.appPath] profile:r.profile];
}
@end
