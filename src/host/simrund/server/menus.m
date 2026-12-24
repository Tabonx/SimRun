// menus.m — SimRun's menu bar (server.h).
#import "server.h"

@implementation SRServer (Menus)
- (void)buildMenus {
  NSMenu *bar = [NSMenu new];
  NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"SimRun"];
  [appMenu addItemWithTitle:@"About SimRun" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
  [appMenu addItem:NSMenuItem.separatorItem];
  NSMenu *runtimes = [[NSMenu alloc] initWithTitle:@"iOS Runtime"];
  runtimes.delegate = self;   // filled when opened: menuNeedsUpdate:
  [appMenu addItemWithTitle:@"iOS Runtime" action:nil keyEquivalent:@""].submenu = runtimes;
  // remote control (remote.md): apps in a web browser
  NSMenu *remote = [[NSMenu alloc] initWithTitle:@"Remote Control"];
  [remote addItemWithTitle:@"Enabled" action:@selector(toggleRemoteControl:) keyEquivalent:@""].target = self;
  [remote addItem:NSMenuItem.separatorItem];
  [remote addItemWithTitle:@"Copy Link" action:@selector(copyRemoteControlLink:) keyEquivalent:@""].target = self;
  [remote addItemWithTitle:@"Reset Link" action:@selector(resetRemoteControlLink:) keyEquivalent:@""].target = self;
  _remoteItem = [appMenu addItemWithTitle:@"Remote Control" action:nil keyEquivalent:@""];
  _remoteItem.submenu = remote;
  [appMenu addItemWithTitle:@"Install Command Line Tool…" action:@selector(installCommandLineTool:) keyEquivalent:@""].target = self;
  [appMenu addItem:NSMenuItem.separatorItem];
  [appMenu addItemWithTitle:@"Hide SimRun" action:@selector(hide:) keyEquivalent:@"h"];
  NSMenuItem *ho = [appMenu addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"];
  ho.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
  [appMenu addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
  [appMenu addItem:NSMenuItem.separatorItem];
  _quitServerItem = [appMenu addItemWithTitle:@"Quit SimRun" action:@selector(terminate:) keyEquivalent:@"q"];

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
  [appCmds addItemWithTitle:@"Relaunch" action:@selector(relaunchFrontApp:) keyEquivalent:@"r"].target = self;
  NSMenuItem *with = [appCmds addItemWithTitle:@"Relaunch With…" action:@selector(relaunchFrontAppWith:) keyEquivalent:@"r"];
  with.target = self;
  with.alternate = YES;
  with.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
  _quitAppItem = [appCmds addItemWithTitle:@"Quit App" action:@selector(quitFrontApp:) keyEquivalent:@""];
  _quitAppItem.target = self;
  [appCmds addItemWithTitle:@"Show Log" action:@selector(showFrontAppLog:) keyEquivalent:@"l"].target = self;
  [appCmds addItemWithTitle:@"Show Keychain Items" action:@selector(showFrontAppKeychain:) keyEquivalent:@""].target = self;
  NSMenuItem *layers = [appCmds addItemWithTitle:@"Show Layers" action:@selector(showFrontAppLayers:) keyEquivalent:@"i"];   // ⌥⌘I
  layers.target = self;
  layers.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;

  NSMenu *win = [[NSMenu alloc] initWithTitle:@"Window"];
  [win addItemWithTitle:@"Launcher" action:@selector(showLauncher:) keyEquivalent:@"0"].target = self;
  [win addItemWithTitle:@"Hub" action:@selector(showHub:) keyEquivalent:@"1"].target = self;
  [win addItemWithTitle:@"Keychain" action:@selector(showKeychain:) keyEquivalent:@"K"].target = self;   // ⇧⌘K
  [win addItem:NSMenuItem.separatorItem];
  [win addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
  [win addItemWithTitle:@"Bring All to Front" action:@selector(arrangeInFront:) keyEquivalent:@""];

  for (NSMenu *m in @[ appMenu, file, edit, appCmds, win ]) {
    NSMenuItem *it = [NSMenuItem new];
    it.submenu = m;
    [bar addItem:it];
  }
  NSApp.mainMenu = bar;
  NSApp.windowsMenu = win;
  for (NSNotificationName n in @[ NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification ]) {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyWindowChanged:) name:n object:nil];
  }
}

// Key equivalents are matched without opening the menu, so move ⌘Q as the key window changes: to "Quit <app>"
// while an app window is key (SimRun itself then quits with ⌥⌘Q), back to "Quit SimRun" otherwise.
- (void)keyWindowChanged:(NSNotification *)n {
  // on resign, NSApp.keyWindow can still be the resigning window
  SRRequest *r = [n.name isEqualToString:NSWindowDidBecomeKeyNotification] ? [self requestForWindow:n.object] : nil;
  _quitAppItem.title = r ? [NSString stringWithFormat:@"Quit %@", r.session.title] : @"Quit App";
  _quitAppItem.keyEquivalent = r ? @"q" : @"";
  _quitServerItem.keyEquivalentModifierMask = NSEventModifierFlagCommand | (r ? NSEventModifierFlagOption : 0);
}

- (SRRequest *)requestForWindow:(NSWindow *)w {
  for (SRRequest *r in _active) {
    if (w && r.session.window == w) {
      return r;
    }
  }
  return nil;
}
- (SRRequest *)frontRequest {
  return [self requestForWindow:NSApp.keyWindow ?: NSApp.mainWindow];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
  SEL a = item.action;
  SRRequest *r = [self frontRequest];
  if (a == @selector(relaunchFrontApp:)) {
    return r.appPath != nil;
  }
  if (a == @selector(relaunchFrontAppWith:)) {
    return r.appPath != nil;
  }
  if (a == @selector(quitFrontApp:) || a == @selector(showFrontAppLog:) || a == @selector(showFrontAppLayers:)) {
    return r != nil;
  }
  if (a == @selector(showFrontAppKeychain:)) {
    return r.appPath != nil;
  }
  if (a == @selector(installCommandLineTool:)) {
    return SRCommandLineTool.canInstall;
  }
  if (a == @selector(toggleRemoteControl:)) {
    item.state = _remote.enabled ? NSControlStateValueOn : NSControlStateValueOff;
    return _remote != nil;
  }
  if (a == @selector(copyRemoteControlLink:) || a == @selector(resetRemoteControlLink:)) {
    return _remote.enabled;
  }
  return YES;
}
- (void)addApp:(id)s {
  _interactive = YES;
  [_launcher addAppWithPanel];
}
- (void)addXcodeBuilds:(id)s {
  _interactive = YES;
  [_launcher addXcodeBuilds];
}
- (void)showLauncher:(id)s {
  _interactive = YES;
  [_launcher show];
}
// Unlike the launcher, it doesn't keep a SimRun that was started for headless apps running, or in the Dock, once it is closed.
- (void)showHub:(id)s {
  [_idleTimer invalidate];
  _idleTimer = nil;
  __weak SRServer *weakSelf = self;
  SRHub.shared.onClose = ^{
    [weakSelf hubClosed];
  };
  [SRHub.shared show];
}
- (void)hubClosed {
  BOOL windows = NO;
  for (SRRequest *r in _active) {
    windows |= !r.session.headless;
  }
  if (_mode == SRModeServe && !_interactive && !windows) {
    NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
  }
  [self scheduleIdleCheck];
}
- (void)quitFrontApp:(id)s {
  [[self frontRequest].session terminate];
}
- (void)showFrontAppLog:(id)s {
  SRRequest *r = [self frontRequest];
  if (r.logPath) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:r.logPath]];
    return;
  }
  [r.session showLog];
}
- (void)showKeychain:(id)s {
  [SRKeychainWindow.shared showWithFilter:nil];
}
- (void)installCommandLineTool:(id)s {
  [SRCommandLineTool install];
}
- (void)toggleRemoteControl:(id)s {
  NSString *err = nil;
  BOOL on = !_remote.enabled;
  if (![_remote setEnabled:on error:&err]) {
    NSAlert *al = [NSAlert new];
    al.messageText = @"Remote control couldn't be turned on";
    al.informativeText = err ?: @"";
    [al runModal];
    return;
  }
  if (!on) {
    return;
  }
  [self copyRemoteControlLink:nil];
  NSAlert *al = [NSAlert new];
  al.messageText = @"Remote control is on";
  al.informativeText = [NSString stringWithFormat:@"Anyone with this link can see and use the apps running in SimRun. It's on the clipboard:\n\n%@\n\n"
                        "On this Mac: %@", _remote.link, _remote.localLink];
  [al runModal];
}
- (void)copyRemoteControlLink:(id)s {
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:_remote.link forType:NSPasteboardTypeString];
}
- (void)resetRemoteControlLink:(id)s {
  [_remote resetAccessKey];
  [self copyRemoteControlLink:nil];
}
- (void)showFrontAppLayers:(id)s {
  SRSession *session = [self frontRequest].session;
  if (session) {
    [SRLayerWindow showForSession:session];
  }
}
- (void)showFrontAppKeychain:(id)s {
  NSString *path = [self frontRequest].appPath;
  if (path) {
    [SRKeychainWindow.shared showWithFilter:[SRAppInfo infoWithPath:path].bundleIdentifier ?: @""];
  }
}
- (void)relaunchFrontApp:(id)s {
  SRRequest *r = [self frontRequest];
  if (r.appPath) {
    [self relaunchApp:[SRAppInfo infoWithPath:r.appPath] profile:r.profile];
  }
}
- (void)relaunchFrontAppWith:(id)s {
  SRRequest *r = [self frontRequest];
  if (!r.appPath) {
    return;
  }
  _interactive = YES;
  [_launcher showLaunchOptionsForApp:[SRAppInfo infoWithPath:r.appPath] profile:r.profile];
}

// SimRun ▸ iOS Runtime: the runtime SimRun's shared services run on (and apps without their own), from the next start.
- (void)menuNeedsUpdate:(NSMenu *)menu {
  [menu removeAllItems];
  [SREnvironment reloadInstalledRuntimes];   // a runtime may have been installed or removed since
  NSArray<SRRuntime *> *installed = SREnvironment.installedRuntimes;
  NSString *pref = SREnvironment.preferredRuntimeBuild;
  NSMenuItem *newest = [menu addItemWithTitle:installed.count ? [NSString stringWithFormat:@"Newest Installed — %@", SREnvironment.newestRuntime.name] : @"Newest Installed"
                                       action:@selector(chooseRuntime:) keyEquivalent:@""];
  newest.target = self;
  newest.state = pref ? NSControlStateValueOff : NSControlStateValueOn;
  [menu addItem:NSMenuItem.separatorItem];
  BOOL listed = NO;
  for (SRRuntime *r in installed) {
    NSMenuItem *it = [menu addItemWithTitle:r.name action:@selector(chooseRuntime:) keyEquivalent:@""];
    it.target = self;
    it.representedObject = r.build;
    if ([r.build isEqualToString:pref]) {
      it.state = NSControlStateValueOn;
      listed = YES;
    }
  }
  if (pref && !listed) {
    NSMenuItem *it = [menu addItemWithTitle:[NSString stringWithFormat:@"%@ (Not Installed)", pref] action:nil keyEquivalent:@""];
    it.state = NSControlStateValueOn;
  }
  // a choice other than the running one waits for the next start; SIMRUN_RUNTIME_ROOT overrides it for this one
  SRRuntime *running = [SRRuntime runtimeAtRoot:SREnvironment.runtimeRoot];
  SRRuntime *chosen = pref ? [SREnvironment installedRuntimeWithBuild:pref] : SREnvironment.newestRuntime;
  NSString *note = nil;
  if (SREnvironment.runtimeRootFromEnvironment) {
    note = [NSString stringWithFormat:@"Using %@ (set by SIMRUN_RUNTIME_ROOT)", running.name ?: SREnvironment.runtimeRoot];
  } else if (![chosen.build isEqualToString:running.build]) {
    note = [NSString stringWithFormat:@"Using %@ until SimRun is reopened", running.name];
  }
  if (note) {
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:note action:nil keyEquivalent:@""].enabled = NO;
  }
}
- (void)chooseRuntime:(NSMenuItem *)item {
  SREnvironment.preferredRuntimeBuild = item.representedObject;
}
@end
