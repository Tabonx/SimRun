// interface.m — see interface.h.
#import "interface.h"
#import "crashes.h"
#import "installed.h"
#import "menubar.h"
#import "phoneserver.h"
#import "settings.h"
#import "device/environment.h"
#import "hub/hub.h"

static NSString *PortName(void) {
  return [SRAppID() stringByAppendingString:@".interface"];
}

// Opens another copy of `app` as the interface. A new app gets the environment of the one that opens it: of a sandbox's server, the
// variables that lead to that server.
static void Open(NSString *app, NSArray<NSString *> *args, void (^done)(BOOL opened)) {
  NSMutableDictionary *environment = [NSProcessInfo.processInfo.environment mutableCopy];
  for (NSString *name in environment.allKeys) {
    if ([name hasPrefix:@"SIMRUN"] && ![name isEqual:@"SIMRUN_PUBLISH_HOME"]) {
      environment[name] = nil;
    }
  }
  BOOL unseen = [args containsObject:@"--quiet"] || [args containsObject:@"--behind"];
  NSTask *open = [NSTask new];
  open.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
  open.arguments = [@[ unseen ? @"-gn" : @"-n", app, @"--args" ] arrayByAddingObjectsFromArray:args];
  open.environment = environment;
  open.terminationHandler = ^(NSTask *task) {
    dispatch_async(dispatch_get_main_queue(), ^{
      done(!task.terminationStatus);
    });
  };
  if (![open launchAndReturnError:nil]) {
    done(NO);
  }
}
void SROpenInterface(NSArray<NSString *> *args) {
  Open(SRAppToOpen(args), args, ^(BOOL opened) {});
}

NSAlert *SRAlert(NSString *title, NSString *text) {
  NSAlert *alert = [NSAlert new];
  alert.messageText = title;
  alert.informativeText = text;
  alert.window.preventsApplicationTerminationWhenModal = NO;
  return alert;
}

void SRSimrun(NSArray<NSString *> *args, void (^done)(NSString *)) {
  NSTask *task = [NSTask new];
  NSPipe *said = [NSPipe pipe];
  task.executableURL = [NSURL fileURLWithPath:[SRLastingApp() stringByAppendingPathComponent:@"Contents/Helpers/simrun"]];
  task.arguments = args;
  task.standardInput = task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
  task.standardError = said;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSError *error = nil;
    NSString *problem = nil;
    if ([task launchAndReturnError:&error]) {
      NSData *text = [said.fileHandleForReading readDataToEndOfFile];
      [task waitUntilExit];
      problem = task.terminationStatus ? [[NSString alloc] initWithData:text encoding:NSUTF8StringEncoding] ?: @"" : nil;
    } else {
      problem = error.localizedDescription;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      done(problem);
    });
  });
}

@implementation SRInterface {
  NSArray<NSString *> *_args;
  CFMessagePortRef _port;
  SRMenuBar *_menuBar;
  dispatch_source_t _published;
  BOOL _outdated;
}
static SRInterface *shared;
+ (SRInterface *)shared {
  return shared;
}
- (instancetype)initWithArguments:(NSArray<NSString *> *)args {
  if ((self = [super init])) {
    _args = args;
  }
  return self;
}

// ---------------------------------------------------------------- one per user
static CFDataRef Asked(CFMessagePortRef port, SInt32 message, CFDataRef data, void *info) {
  NSArray *args = data ? [NSPropertyListSerialization propertyListWithData:(__bridge NSData *)data options:0 format:nil error:nil] : nil;
  dispatch_async(dispatch_get_main_queue(), ^{
    [shared show:args];
  });
  pid_t me = getpid();
  return CFDataCreate(NULL, (const UInt8 *)&me, sizeof me);
}
- (BOOL)claim {
  _port = CFMessagePortCreateLocal(NULL, (__bridge CFStringRef)PortName(), Asked, NULL, NULL);
  if (!_port) {
    return NO;
  }
  CFRunLoopSourceRef source = CFMessagePortCreateRunLoopSource(NULL, _port, 0);
  CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
  CFRelease(source);
  return YES;
}
- (void)handOver {
  CFMessagePortRef port = CFMessagePortCreateRemote(NULL, (__bridge CFStringRef)PortName());
  if (!port) {
    return;
  }
  NSData *data = [NSPropertyListSerialization dataWithPropertyList:_args format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
  CFDataRef reply = NULL;
  CFMessagePortSendRequest(port, 0, (__bridge CFDataRef)data, 2, 5, kCFRunLoopDefaultMode, &reply);
  NSRunningApplication *first = reply && CFDataGetLength(reply) == sizeof(pid_t)
      ? [NSRunningApplication runningApplicationWithProcessIdentifier:*(const pid_t *)CFDataGetBytePtr(reply)] : nil;
  if (first && NSApp.active) {
    [NSApp yieldActivationToApplication:first];
    [first activateFromApplication:NSRunningApplication.currentApplication options:0];
  }
}

// ---------------------------------------------------------------- its life
- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
  NSArray *files = [urls valueForKey:@"path"];
  if (_port) {
    [self show:files];
  } else {
    _args = [_args arrayByAddingObjectsFromArray:files];
  }
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
  NSString *app = SRAppToOpen(_args);
  if (![app isEqualToString:SRAppBundle().bundlePath]) {
    Open(app, _args, ^(BOOL opened) {
      exit(!opened);
    });
    return;
  }
  if (![self claim]) {
    [self handOver];
    exit(0);
  }
  NSApp.mainMenu = [self menu];
  _menuBar = [SRMenuBar new];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowWillClose:) name:NSWindowWillCloseNotification object:nil];
  [self settingsChanged];
  [SRLoginItem update];
  SRKeepPhoneServer([_args containsObject:@"--login"]);
  __weak SRInterface *weakSelf = self;
  _published = SRWhenPublished(^{
    [weakSelf restartIfUnseen];
  });
  [self show:_args];
}
// What the arguments of another one, or its own, ask for.
- (void)show:(NSArray<NSString *> *)args {
  NSMutableArray<NSString *> *files = [NSMutableArray array];
  for (NSString *arg in args) {
    if (![arg hasPrefix:@"-"]) {
      [files addObject:arg];
    }
  }
  if ([args containsObject:@"--quiet"]) {
    [self settle];
    return;
  }
  if (files.count) {
    [self launcherWith:files];
  } else if ([args containsObject:@"--settings"]) {
    [self showSettings:nil];
  } else if ([args containsObject:@"--behind"]) {
    [SRHub.shared showInFront:NO];
  } else {
    [self showAllRuns:nil];
  }
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
  if (!visible) {
    [self showAllRuns:nil];
  }
  return YES;
}
- (BOOL)hasWindow {
  for (NSWindow *w in NSApp.windows) {
    if ((w.visible || w.miniaturized) && (w.styleMask & NSWindowStyleMaskTitled)) {
      return YES;
    }
  }
  return NSApp.hidden;
}
- (void)windowWillClose:(NSNotification *)n {
  dispatch_async(dispatch_get_main_queue(), ^{
    [self settle];
  });
}
- (void)settingsChanged {
  _menuBar.shown = [SRDefaults() boolForKey:SRWelcomedKey] && SRIsOn(SRMenuBarKey);
}
// Without a window it has no Dock icon, and without its menu bar item either it isn't needed.
- (void)settle {
  if (self.hasWindow) {
    return;
  }
  NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
  [self restartIfUnseen];
  if (!_menuBar.shown && !_outdated) {
    [NSApp terminate:nil];
  }
}
- (void)restartIfUnseen {
  NSString *published = SRPublishedApp();
  if (!_published || _outdated || self.hasWindow || !published || [SRRealPath(published) isEqualToString:SRRealPath(SRAppBundle().bundlePath)]) {
    return;
  }
  _outdated = YES;
  CFMessagePortInvalidate(_port);
  Open(SRRealPath(published), @[ @"--quiet" ], ^(BOOL opened) {
    if (opened) {
      [NSApp terminate:nil];
    } else {
      self->_outdated = NO;
      [self claim];
    }
  });
}

// ---------------------------------------------------------------- what it shows
- (void)showAllRuns:(id)sender {
  [SRHub.shared showInFront:YES];
  if (![SRDefaults() boolForKey:SRWelcomedKey]) {
    [SRSettings welcomeIn:SRHub.shared.window];
  }
}
- (void)showSettings:(id)sender {
  [SRSettings.shared show];
}
- (void)runApp:(id)sender {
  [self launcherWith:@[]];
}
- (void)launcherWith:(NSArray<NSString *> *)files {
  if (!SREnvironment.runtimeRoot) {
    [self say:@"No iOS Simulator runtime found" because:@"Install an iOS Simulator runtime in Xcode (Settings ▸ Components), then open SimRun again."];
    [self settle];
    return;
  }
  [NSApp yieldActivationToApplicationWithBundleIdentifier:[SRAppID() stringByAppendingString:@".server"]];
  SRSimrun([@[ @"launcher" ] arrayByAddingObjectsFromArray:files], ^(NSString *problem) {
    if (problem) {
      [self say:@"The app can’t be opened" because:problem];
    }
    [self settle];
  });
}
- (void)say:(NSString *)title because:(NSString *)why {
  [NSApp activate];
  [SRAlert(title, why) runModal];
}

- (NSMenu *)menu {
  NSMenu *(^titled)(NSString *) = ^(NSString *title) {
    return [[NSMenu alloc] initWithTitle:title];
  };
  void (^add)(NSMenu *, NSString *, SEL, NSString *, NSEventModifierFlags) = ^(NSMenu *menu, NSString *title, SEL action, NSString *key, NSEventModifierFlags more) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
    item.keyEquivalentModifierMask = NSEventModifierFlagCommand | more;
  };
  NSMenu *app = titled(@"SimRun"), *file = titled(@"File"), *edit = titled(@"Edit"), *window = titled(@"Window"), *bar = [NSMenu new];
  add(app, @"About SimRun", @selector(orderFrontStandardAboutPanel:), @"", 0);
  [app addItem:NSMenuItem.separatorItem];
  add(app, @"Settings…", @selector(showSettings:), @",", 0);
  [app addItem:NSMenuItem.separatorItem];
  add(app, @"Hide SimRun", @selector(hide:), @"h", 0);
  add(app, @"Hide Others", @selector(hideOtherApplications:), @"h", NSEventModifierFlagOption);
  add(app, @"Show All", @selector(unhideAllApplications:), @"", 0);
  [app addItem:NSMenuItem.separatorItem];
  add(app, @"Quit SimRun", @selector(terminate:), @"q", 0);
  add(file, @"Run App…", @selector(runApp:), @"n", 0);
  [file addItem:NSMenuItem.separatorItem];
  add(file, @"Close Window", @selector(performClose:), @"w", 0);
  add(edit, @"Undo", @selector(undo:), @"z", 0);
  add(edit, @"Redo", @selector(redo:), @"z", NSEventModifierFlagShift);
  [edit addItem:NSMenuItem.separatorItem];
  add(edit, @"Cut", @selector(cut:), @"x", 0);
  add(edit, @"Copy", @selector(copy:), @"c", 0);
  add(edit, @"Paste", @selector(paste:), @"v", 0);
  add(edit, @"Select All", @selector(selectAll:), @"a", 0);
  add(window, @"Show All Runs", @selector(showAllRuns:), @"o", NSEventModifierFlagOption);
  [window addItem:NSMenuItem.separatorItem];
  add(window, @"Minimize", @selector(performMiniaturize:), @"m", 0);
  add(window, @"Bring All to Front", @selector(arrangeInFront:), @"", 0);
  for (NSMenu *m in @[ app, file, edit, window ]) {
    [bar addItemWithTitle:m.title action:nil keyEquivalent:@""].submenu = m;
  }
  NSApp.windowsMenu = window;
  return bar;
}
@end

int SRRunInterface(int argc, char **argv) {
  if (!NSBundle.mainBundle.bundleIdentifier) {
    fprintf(stderr, "simrund: this is SimRun's server without its app, and takes --serve\n");
    return 2;
  }
  NSMutableArray<NSString *> *args = [NSMutableArray array];
  for (int i = 1; i < argc; i++) {
    if (argv[i][0] == '-' && argv[i][1] != '-') {   // -Key value: a setting
      i++;
    } else {
      [args addObject:!strncmp(argv[i], "--", 2) ? @(argv[i]) : [NSURL fileURLWithPath:@(argv[i])].path];
    }
  }
  // One that is to have the focus has to be a regular app from the start.
  BOOL unseen = [args containsObject:@"--quiet"] || [args containsObject:@"--behind"];
  NSApplication *app = NSApplication.sharedApplication;
  app.activationPolicy = unseen ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular;
  shared = [[SRInterface alloc] initWithArguments:args];
  app.delegate = shared;
  [app run];
  return 0;
}
