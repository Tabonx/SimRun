// settings.m — see settings.h.
#import "settings.h"
#import "installed.h"
#import "interface.h"
#import "device/runtime.h"
#import "device/environment.h"
#import "running/running.h"
#import "window.h"
#include "simrund_proto.h"

NSString *const SRMenuBarKey = @"MenuBarItem", *const SRQuitUnusedKey = @"QuitUnusedRuns", *const SRWelcomedKey = @"Welcomed";
static const CGFloat kWidth = 440;

BOOL SRIsOn(NSString *key) {
  return ![SRDefaults() objectForKey:key] || [SRDefaults() boolForKey:key];
}

static NSTextField *Label(NSString *text, BOOL small) {
  NSTextField *label = [NSTextField wrappingLabelWithString:text];
  label.selectable = NO;
  if (small) {
    label.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    label.textColor = NSColor.secondaryLabelColor;
  }
  return label;
}
static NSStackView *Stack(NSUserInterfaceLayoutOrientation way, CGFloat spacing, NSArray<NSView *> *views) {
  NSStackView *stack = [NSStackView stackViewWithViews:views];
  stack.orientation = way;
  stack.spacing = spacing;
  stack.alignment = way == NSUserInterfaceLayoutOrientationVertical ? NSLayoutAttributeLeading : NSLayoutAttributeCenterY;
  return stack;
}
@interface SRSettings () <NSWindowDelegate>
@end
@implementation SRSettings {
  NSWindow *_window;
  NSButton *_menuBar, *_login, *_quitUnused;
  NSPopUpButton *_runtime;
  NSTextField *_runtimeNote;
  NSStackView *_all;
  NSTimer *_timer;
  BOOL _asking;
}
+ (SRSettings *)shared {
  static SRSettings *settings;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    settings = [SRSettings new];
  });
  return settings;
}

- (NSButton *)check:(NSString *)title action:(SEL)action {
  return [NSButton checkboxWithTitle:title target:self action:action];
}
- (instancetype)init {
  if (!(self = [super init])) {
    return nil;
  }
  NSUserInterfaceLayoutOrientation down = NSUserInterfaceLayoutOrientationVertical, across = NSUserInterfaceLayoutOrientationHorizontal;
  _menuBar = [self check:[NSString stringWithFormat:@"Show %@ in the menu bar", SRAppName()] action:@selector(changeMenuBar:)];
  _login = [self check:@"Open at login" action:@selector(changeLogin:)];
  _quitUnused = [self check:@"Quit runs that nobody has used for 30 minutes" action:@selector(changeQuitUnused:)];
  _runtime = [NSPopUpButton new];
  _runtime.target = self;
  _runtime.action = @selector(changeRuntime:);
  _runtime.accessibilityLabel = @"Default iOS";
  _runtimeNote = Label(@"", YES);
  _runtimeNote.hidden = YES;   // until a server has said

  NSBox *line = [NSBox new];
  line.boxType = NSBoxSeparator;
  _all = Stack(down, 12, @[ _menuBar, _login, _quitUnused, line, Stack(across, 8, @[ Label(@"Default iOS", NO), _runtime ]), _runtimeNote ]);
  _all.edgeInsets = NSEdgeInsetsMake(20, 24, 20, 24);
  _all.translatesAutoresizingMaskIntoConstraints = NO;
  _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, kWidth, 400) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                          backing:NSBackingStoreBuffered defer:YES];
  _window.title = @"Settings";
  _window.releasedWhenClosed = NO;
  _window.delegate = self;
  NSView *content = [NSView new];
  [content addSubview:_all];
  _window.contentView = content;
  [NSLayoutConstraint activateConstraints:@[
    [_all.leadingAnchor constraintEqualToAnchor:content.leadingAnchor], [_all.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
    [_all.topAnchor constraintEqualToAnchor:content.topAnchor], [content.widthAnchor constraintEqualToConstant:kWidth],
  ]];
  return self;
}

// As tall as what it shows, with the title bar staying where it is.
- (void)fit {
  NSRect frame = [_window frameRectForContentRect:NSMakeRect(0, 0, kWidth, _all.fittingSize.height)];
  frame.origin = NSMakePoint(NSMinX(_window.frame), NSMaxY(_window.frame) - NSHeight(frame));
  [_window setFrame:frame display:YES];
}
- (void)show {
  [self refresh];
  [self fillRuntimes];
  if (!_window.visible) {
    [self fit];
    [_window center];
  }
  SROpenWindow(_window, YES);
  [self ask];
  [_timer invalidate];
  _timer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t) {
    [self ask];
  }];
}
- (void)windowWillClose:(NSNotification *)n {
  [_timer invalidate];
  _timer = nil;
}

- (void)refresh {
  _menuBar.state = SRIsOn(SRMenuBarKey) && [SRDefaults() boolForKey:SRWelcomedKey];
  _login.state = SRLoginItem.on;
  _login.enabled = _menuBar.state;   // without its menu bar item nothing would show that it has opened
  _quitUnused.state = SRIsOn(SRQuitUnusedKey);
}
- (void)changeMenuBar:(id)sender {
  [SRDefaults() setBool:_menuBar.state forKey:SRMenuBarKey];
  [SRDefaults() setBool:YES forKey:SRWelcomedKey];
  if (!_menuBar.state) {
    SRLoginItem.on = NO;
  }
  [SRInterface.shared settingsChanged];
  [self refresh];
}
- (void)changeLogin:(id)sender {
  SRLoginItem.on = _login.state;
  [self refresh];
}
- (void)changeQuitUnused:(id)sender {
  [SRDefaults() setBool:_quitUnused.state forKey:SRQuitUnusedKey];
}
// ---------------------------------------------------------------- iOS
- (void)fillRuntimes {
  [SREnvironment reloadInstalledRuntimes];   // one may have been installed or removed since
  NSString *chosen = SREnvironment.preferredRuntimeBuild;
  SRRuntime *newest = SREnvironment.newestRuntime;
  [_runtime removeAllItems];
  [_runtime.menu addItemWithTitle:newest ? [NSString stringWithFormat:@"Newest, %@", newest.name] : @"Newest" action:nil keyEquivalent:@""];
  [_runtime.menu addItem:NSMenuItem.separatorItem];
  for (SRRuntime *r in SREnvironment.installedRuntimes) {
    [_runtime.menu addItemWithTitle:r.name action:nil keyEquivalent:@""].representedObject = r.build;
  }
  if (chosen && ![SREnvironment installedRuntimeWithBuild:chosen]) {
    [_runtime.menu addItemWithTitle:[chosen stringByAppendingString:@" (not installed)"] action:nil keyEquivalent:@""].representedObject = chosen;
  }
  [_runtime selectItemAtIndex:chosen ? [_runtime indexOfItemWithRepresentedObject:chosen] : 0];
}
- (void)changeRuntime:(id)sender {
  SREnvironment.preferredRuntimeBuild = _runtime.selectedItem.representedObject;
  [self ask];
}

// ---------------------------------------------------------------- the server's part
static NSDictionary *Ask(NSDictionary *request) {
  char socket[1024];
  simrund_socket_path(socket, sizeof socket);
  return SRAskServer(@(socket), request, 5);
}
- (void)ask {
  if (_asking) {
    return;
  }
  _asking = YES;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSDictionary *status = Ask(@{ @"action": @"status" });
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_asking = NO;
      [self showRuntime:status[@"runtime"]];
      [self fit];
    });
  });
}
- (void)showRuntime:(NSString *)running {
  NSString *build = _runtime.selectedItem.representedObject;
  NSString *chosen = (build ? [SREnvironment installedRuntimeWithBuild:build] : SREnvironment.newestRuntime).name;
  _runtimeNote.stringValue = running && chosen && ![running isEqualToString:chosen] ? [NSString stringWithFormat:@"Until its server restarts, SimRun uses %@.", running] : @"";
  _runtimeNote.hidden = !_runtimeNote.stringValue.length;
}
// ---------------------------------------------------------------- the first launch
+ (void)welcomeIn:(NSWindow *)window {
  if (window.attachedSheet) {
    return;
  }
  NSButton *(^check)(NSString *) = ^(NSString *title) {
    NSButton *button = [NSButton checkboxWithTitle:title target:nil action:nil];
    button.state = NSControlStateValueOn;
    return button;
  };
  NSButton *menuBar = check([NSString stringWithFormat:@"Keep %@ in the menu bar", SRAppName()]), *login = check(@"Open at login");
  NSAlert *alert = SRAlert([@"Welcome to " stringByAppendingString:SRAppName()], @"It runs your apps in Mac windows and shows what agents run.");
  NSStackView *checks = Stack(NSUserInterfaceLayoutOrientationVertical, 8, @[ menuBar, login ]);
  checks.frame = (NSRect){ NSZeroPoint, checks.fittingSize };
  alert.accessoryView = checks;
  [alert addButtonWithTitle:@"Continue"];
  [alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
    if (response != NSAlertFirstButtonReturn) {
      return;
    }
    [SRDefaults() setBool:menuBar.state forKey:SRMenuBarKey];
    [SRDefaults() setBool:YES forKey:SRWelcomedKey];
    SRLoginItem.on = login.state && menuBar.state;
    [SRInterface.shared settingsChanged];
  }];
}
@end
