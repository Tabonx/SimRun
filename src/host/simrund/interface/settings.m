// settings.m — see settings.h.
#import "settings.h"
#import "clitool.h"
#import "installed.h"
#import "interface.h"
#import "device/environment.h"
#import "remote/remote.h"
#import "running/running.h"
#import "window.h"
#include "simrund_proto.h"
#import <CoreImage/CoreImage.h>

NSString *const SRMenuBarKey = @"MenuBarItem", *const SRQuitUnusedKey = @"QuitUnusedRuns", *const SRWelcomedKey = @"Welcomed";
static const CGFloat kWidth = 440, kCode = 132;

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
static NSImage *CodeOf(NSString *link) {
  CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator" withInputParameters:@{ @"inputMessage": [link dataUsingEncoding:NSUTF8StringEncoding] }];
  CIImage *code = filter.outputImage;
  NSCIImageRep *rep = [NSCIImageRep imageRepWithCIImage:[code imageByApplyingTransform:CGAffineTransformMakeScale(8, 8)]];
  NSImage *image = [[NSImage alloc] initWithSize:rep.size];
  [image addRepresentation:rep];
  return image;
}

@interface SRSettings () <NSWindowDelegate>
@end
@implementation SRSettings {
  NSWindow *_window;
  NSButton *_menuBar, *_login, *_quitUnused, *_phone, *_command;
  NSPopUpButton *_runtime;
  NSTextField *_runtimeNote, *_phoneState;
  NSImageView *_code;
  NSStackView *_all, *_link, *_stopped;
  NSString *_shownLink;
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
  _phone = [self check:@"Let my phone see and use the runs" action:@selector(changePhone:)];
  _phoneState = Label(@"", YES);
  _code = [NSImageView new];
  _code.accessibilityLabel = @"QR code of the link for the phone";
  NSButton *copy = [NSButton buttonWithTitle:@"Copy Link" target:self action:@selector(copyLink:)];
  NSButton *renew = [NSButton buttonWithTitle:@"New Link…" target:self action:@selector(newLink:)];
  NSTextField *warning = Label(@"Anyone with this link can use the apps. Open it only on a network you trust, or over a VPN.", YES);
  _link = Stack(across, 16, @[ _code, Stack(down, 10, @[ warning, Stack(across, 8, @[ copy, renew ]) ]) ]);
  _stopped = Stack(across, 8, @[ Label(@"Stopped: no server is running.", NO), [NSButton buttonWithTitle:@"Start Server" target:self action:@selector(startServer:)] ]);
  _runtimeNote.hidden = _stopped.hidden = _link.hidden = YES;   // until a server has said
  _command = [NSButton buttonWithTitle:@"Install…" target:self action:@selector(installCommand:)];

  NSBox *(^line)(void) = ^{
    NSBox *box = [NSBox new];
    box.boxType = NSBoxSeparator;
    return box;
  };
  NSStackView *phone = Stack(down, 10, @[ Stack(across, 8, @[ _phone, _phoneState ]), _stopped, _link ]);
  phone.hidden = ![SRAppBundle() pathForResource:@"remote" ofType:@"html"];   // make REMOTE=0
  NSStackView *command = Stack(across, 8, @[ Label(@"The simrun command, for terminals and agents", NO), _command ]);
  command.hidden = SRAppKind() != nil;
  _all = Stack(down, 12, @[ _menuBar, _login, _quitUnused, line(), Stack(across, 8, @[ Label(@"Default iOS", NO), _runtime ]), _runtimeNote, line(), phone, line(), command ]);
  if (phone.hidden || command.hidden) {
    [_all.arrangedSubviews[8] setHidden:YES];
  }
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
    [_code.widthAnchor constraintEqualToConstant:kCode], [_code.heightAnchor constraintEqualToConstant:kCode],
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
  BOOL installed = SRCommandLineTool.installed;
  _command.title = installed ? @"Installed" : @"Install…";
  _command.enabled = !installed && SRCommandLineTool.canInstall;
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
- (void)installCommand:(id)sender {
  [SRCommandLineTool installThen:^{
    [self refresh];
  }];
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
    NSDictionary *status = Ask(@{ @"action": @"status" }), *remote = status[@"error"] ? nil : Ask(@{ @"action": @"remote" });
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_asking = NO;
      [self showRuntime:status[@"runtime"]];
      [self showPhone:remote];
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
- (void)showPhone:(NSDictionary *)remote {   // nil: no server is running
  BOOL on = remote ? [remote[@"enabled"] boolValue] : [SRDefaults() boolForKey:SRRemoteEnabledKey];
  int viewers = [remote[@"viewers"] intValue];
  _phone.state = on;
  _phoneState.stringValue = viewers ? [NSString stringWithFormat:@"%d connected", viewers] : @"";
  _stopped.hidden = !on || remote;
  _link.hidden = !on || !remote;
  if (remote[@"link"] && ![remote[@"link"] isEqual:_shownLink]) {
    _shownLink = remote[@"link"];
    _code.image = CodeOf(_shownLink);
  }
}
- (void)say:(NSString *)title because:(NSString *)why {
  [SRAlert(title, why) beginSheetModalForWindow:_window completionHandler:nil];
}
- (void)simrun:(NSArray<NSString *> *)args orSay:(NSString *)failure {
  SRSimrun(args, ^(NSString *problem) {
    if (problem) {
      [self say:failure because:problem];
    }
    [self ask];
  });
}
- (void)changePhone:(id)sender {
  if (_phone.state) {
    [self simrun:@[ @"remote", @"on" ] orSay:@"The phone can’t connect"];
    return;
  }
  [SRDefaults() setBool:NO forKey:SRRemoteEnabledKey];   // also when there is no server to say it to
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    Ask(@{ @"action": @"remote", @"enable": @NO });
    dispatch_async(dispatch_get_main_queue(), ^{
      [self ask];
    });
  });
}
- (void)startServer:(id)sender {
  [self simrun:@[ @"remote", @"on" ] orSay:@"The server didn’t start"];
}
- (void)copyLink:(id)sender {
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:_shownLink forType:NSPasteboardTypeString];
}
- (void)newLink:(id)sender {
  NSAlert *alert = SRAlert(@"Make a new link?", @"The link there is stops working, and whoever uses it is disconnected.");
  [alert addButtonWithTitle:@"New Link"];
  [alert addButtonWithTitle:@"Cancel"];
  [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
    if (response == NSAlertFirstButtonReturn) {
      [self simrun:@[ @"remote", @"new-link" ] orSay:@"There is no new link"];
    }
  }];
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
  NSButton *menuBar = check([NSString stringWithFormat:@"Keep %@ in the menu bar", SRAppName()]), *login = check(@"Open at login"), *command = check(@"Install the simrun command");
  command.enabled = SRCommandLineTool.canInstall && !SRCommandLineTool.installed;
  command.hidden = SRAppKind() != nil;
  NSAlert *alert = SRAlert([@"Welcome to " stringByAppendingString:SRAppName()], @"It runs your apps in Mac windows and shows what agents run.");
  NSStackView *checks = Stack(NSUserInterfaceLayoutOrientationVertical, 8, @[ menuBar, login, command ]);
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
    if (command.enabled && command.state) {
      [SRCommandLineTool installThen:^{}];
    }
  }];
}
@end
