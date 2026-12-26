// sheet.m — see sheet.h.
#import "sheet.h"
#import "question.h"
#import "apps/appdata.h"
#import "interface/interface.h"
#import "running/running.h"
#import "session/stateview.h"
#import "sim2host/camerahost.h"
#import "window.h"
#include "simrund_proto.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static const CGFloat kWidth = 440, kLabels = 104, kFields = kWidth - kLabels - 10;
static const NSInteger kMissing = 1;   // the tag of what was chosen once and isn't there

// ---------------------------------------------------------------- the data
static BOOL IsTaken(NSString *profile, NSString *identifier) {
  return [NSFileManager.defaultManager fileExistsAtPath:[SREnvironment containerPathForIdentifier:identifier profile:profile]];
}
static NSString *FreeProfile(NSString *identifier) {
  for (int i = 2;; i++) {
    NSString *name = [NSString stringWithFormat:@"Profile %d", i];
    if (!IsTaken(name, identifier)) {
      return name;
    }
  }
}
static NSString *ShownProfile(NSString *profile) {
  return [SREnvironment normalizedProfile:profile] ?: @"Default";
}
void SRStartOnceAgreed(SRRun *run, NSWindow *window, void (^done)(BOOL)) {
  if (!run.empty && !run.state) {
    [run start];
    done(YES);
    return;
  }
  SRDataQuestion *question = [SRDataQuestion new];
  question.identifier = run.build.identifier;
  question.name = run.build.name;
  question.profile = run.profile;
  question.state = run.state;
  question.socket = run.socket ?: SROwnSocket();
  question.offersNewProfile = !run.replaces;
  [question askOn:window then:^(SRDataAnswer answer) {
    if (answer == SRDataNewProfile) {
      run.options = run.options ?: [SRRunOptions optionsFor:run.build.identifier profile:run.profile];
      run.profile = FreeProfile(run.build.identifier);
      run.empty = NO;
    }
    if (answer != SRDataCancel) {
      [run start];
    }
    done(answer != SRDataCancel);
  }];
}

// ---------------------------------------------------------------- its parts
static NSTextField *Label(NSString *text) {
  return [NSTextField labelWithString:text];
}
static NSTextField *Note(NSString *text) {
  NSTextField *note = [NSTextField wrappingLabelWithString:text];
  note.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
  note.textColor = NSColor.secondaryLabelColor;
  note.selectable = NO;
  note.preferredMaxLayoutWidth = kFields;
  return note;
}
static NSGridView *Form(NSArray<NSArray<NSView *> *> *rows) {
  NSGridView *form = [NSGridView gridViewWithViews:rows];
  form.rowSpacing = 8;
  form.columnSpacing = 10;
  form.rowAlignment = NSGridRowAlignmentFirstBaseline;
  [form columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
  [form columnAtIndex:0].width = kLabels;
  [form columnAtIndex:1].width = kFields;
  for (NSArray<NSView *> *row in rows) {
    if ([row[1] isKindOfClass:NSPopUpButton.class]) {
      [row[1].widthAnchor constraintEqualToConstant:kFields].active = YES;
    }
    if ([row[1] isKindOfClass:NSScrollView.class]) {
      [form cellForView:row[0]].customPlacementConstraints = @[ [row[0].topAnchor constraintEqualToAnchor:row[1].topAnchor constant:4] ];
    }
    if ([row[0] isKindOfClass:NSTextField.class]) {
      row[1].accessibilityLabel = [(NSTextField *)row[0] stringValue];
    }
  }
  return form;
}
static NSMenuItem *Add(NSPopUpButton *menu, NSString *title, id value) {
  NSMenuItem *item = [menu.menu addItemWithTitle:title action:nil keyEquivalent:@""];   // titles may repeat
  item.representedObject = value;
  return item;
}
static void Select(NSPopUpButton *menu, id value) {
  for (NSMenuItem *item in menu.itemArray) {
    if (item.representedObject == value || [item.representedObject isEqual:value]) {
      [menu selectItem:item];
      return;
    }
  }
}

@interface SRRunField : NSTextView
@end
@implementation SRRunField
- (void)insertTab:(id)sender {
  [self.window selectNextKeyView:nil];
}
- (void)insertBacktab:(id)sender {
  [self.window selectPreviousKeyView:nil];
}
@end

@interface SRRunSection : NSObject
@property NSString *title;
@property NSView *form;
@property NSButton *button;
@property NSTextField *summary;
@property (copy) NSString * (^says)(void);
@end
@implementation SRRunSection
@end

@interface SRRunSheet () <NSWindowDelegate, NSTextViewDelegate, NSTextFieldDelegate>
@end
@implementation SRRunSheet {
  SRRun *_run;
  SRRunOptions *_options;
  NSArray<SRBuild *> *_builds;
  dispatch_block_t _done;
  NSWindow *_window, *_parent;
  NSPopUpButton *_build, *_profile, *_device, *_system, *_start, *_clock, *_network, *_microphone, *_camera;
  NSTextField *_name, *_message;
  NSGridView *_form;
  NSButton *_watchApp, *_dated, *_micLoop, *_cameraLoop, *_go, *_new;
  NSDatePicker *_date;
  NSTextView *_arguments, *_environment;
  NSDictionary<NSString *, NSButton *> *_switches;           // by variable: on while that isn't set
  NSArray<SRRunSection *> *_sections;
  NSArray<NSDictionary *> *_running;                         // in the server that is to have the run
  NSString *_replaces, *_replacedProfile;
  int _protocol;
  BOOL _own;
}
static NSMutableSet<SRRunSheet *> *shown;

+ (void)showFor:(SRRun *)run builds:(NSArray<SRBuild *> *)builds on:(NSWindow *)window then:(dispatch_block_t)done {
  shown = shown ?: [NSMutableSet set];
  SRRunSheet *sheet = [[SRRunSheet alloc] initWithRun:run builds:builds];
  [shown addObject:sheet];
  sheet->_done = done;
  sheet->_parent = window;
  if (window) {
    [window beginSheet:sheet->_window completionHandler:nil];
  } else {
    [sheet->_window center];
    SROpenWindow(sheet->_window, YES);
  }
}
- (instancetype)initWithRun:(SRRun *)run builds:(NSArray<SRBuild *> *)builds {
  if (!(self = [super init])) {
    return nil;
  }
  _run = run;
  _replaces = run.replaces;
  _replacedProfile = run.profile;
  _own = !run.socket || [run.socket isEqual:SROwnSocket()];
  _protocol = SIMRUND_PROTOCOL;
  _options = run.options ?: [SRRunOptions optionsFor:run.build.identifier profile:run.profile];
  _builds = [builds containsObject:run.build] ? builds : [@[ run.build ] arrayByAddingObjectsFromArray:builds ?: @[]];
  _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, kWidth + 40, 400) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                          backing:NSBackingStoreBuffered defer:YES];
  _window.releasedWhenClosed = NO;
  _window.title = [NSString stringWithFormat:_replaces ? @"Relaunch %@" : @"Run %@", run.build.name];
  _window.titleVisibility = NSWindowTitleHidden;
  _window.preventsApplicationTerminationWhenModal = NO;
  _window.delegate = self;
  [self makeContent];
  [self fill];
  [self ask];
  return self;
}

- (NSPopUpButton *)menu {
  NSPopUpButton *menu = [NSPopUpButton new];
  menu.target = self;
  menu.action = @selector(changed:);
  return menu;
}
- (NSButton *)box:(NSString *)title {
  return [NSButton checkboxWithTitle:title target:self action:@selector(changed:)];
}
- (NSScrollView *)field:(NSTextView *)field lines:(CGFloat)lines {
  field.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
  field.richText = NO;
  field.automaticQuoteSubstitutionEnabled = field.automaticDashSubstitutionEnabled = field.automaticTextReplacementEnabled = field.automaticSpellingCorrectionEnabled = NO;
  field.textContainerInset = NSMakeSize(0, 4);
  field.autoresizingMask = NSViewWidthSizable;
  field.allowsUndo = YES;
  field.delegate = self;
  NSScrollView *scroll = [NSScrollView new];
  scroll.documentView = field;
  scroll.hasVerticalScroller = YES;
  scroll.borderType = NSBezelBorder;
  [scroll.widthAnchor constraintEqualToConstant:kFields].active = YES;
  [scroll.heightAnchor constraintEqualToConstant:lines * 16 + 10].active = YES;
  return scroll;
}
- (SRRunSection *)section:(NSString *)title form:(NSArray *)rows says:(NSString * (^)(void))says {
  SRRunSection *section = [SRRunSection new];
  section.title = title;
  section.form = Form(rows);
  section.form.hidden = YES;
  section.says = says;
  section.button = [NSButton buttonWithTitle:title image:[NSImage imageWithSystemSymbolName:@"chevron.right" accessibilityDescription:nil] target:self action:@selector(toggle:)];
  section.button.bordered = NO;
  section.button.imagePosition = NSImageLeading;
  section.button.imageHugsTitle = YES;
  section.summary = Label(@"");
  section.summary.textColor = NSColor.secondaryLabelColor;
  section.summary.lineBreakMode = NSLineBreakByTruncatingTail;
  [section.summary setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  return section;
}
- (void)makeContent {
  __weak SRRunSheet *me = self;
  NSView *none = NSGridCell.emptyContentView;
  NSTextField *title = Label(_window.title);
  title.font = [NSFont systemFontOfSize:15 weight:NSFontWeightBold];
  _build = [self menu];
  _profile = [self menu];
  _device = [self menu];
  _system = [self menu];
  _start = [self menu];
  _name = [NSTextField textFieldWithString:FreeProfile(_run.build.identifier)];
  _name.delegate = self;
  [_name.widthAnchor constraintEqualToConstant:kFields].active = YES;
  _watchApp = [self box:@""];
  _message = Note(@"");
  _new = SRBlockButton(@"Run in a New Profile", ^{
    [me goInNew];
  });
  _form = Form(@[ @[ Label(@"Build"), _build ], @[ Label(@"Profile"), _profile ], @[ Label(@"Name"), _name ], @[ Label(@"Device"), _device ],
                  @[ Label(@"System"), _system ], @[ Label(@"Start with"), _start ], @[ Label(@"Watch app"), _watchApp ], @[ none, _message ], @[ none, _new ] ]);

  _arguments = [SRRunField new];
  _environment = [SRRunField new];
  _arguments.accessibilityLabel = @"Arguments";
  _environment.accessibilityLabel = @"Environment";
  _dated = [self box:@"Start on"];
  _date = [NSDatePicker new];
  _date.datePickerElements = NSDatePickerElementFlagYearMonthDay | NSDatePickerElementFlagHourMinute;
  _date.dateValue = NSDate.date;
  _date.target = self;
  _date.action = @selector(changed:);
  _date.accessibilityLabel = @"Start date";
  NSStackView *dated = [NSStackView stackViewWithViews:@[ _dated, _date ]];
  _clock = [self menu];
  Add(_clock, @"As the Mac", nil);
  for (NSString *speed in @[ @"2", @"10", @"60" ]) {
    Add(_clock, [speed stringByAppendingString:@" Times Faster"], speed);
  }
  Add(_clock, @"Only While a Script Runs", @"manual");
  _network = [self menu];
  Add(_network, @"As the Mac", nil);
  Add(_network, @"Slow", @"slow");
  Add(_network, @"Offline", @"offline");
  _microphone = [self menu];
  _camera = [self menu];
  _micLoop = [self box:@"Play the file over and over"];
  _cameraLoop = [self box:@"Play the file over and over"];
  NSDictionary *names = @{ @"AUDIO_MUTE": @"Play its sound", @"PBOARD_DISABLE": @"Clipboard", @"SANDBOX": @"Files", @"DOCPICKER_DISABLE": @"File panels", @"DRAG_DISABLE": @"Drag and drop",
                           @"LOCALE_DISABLE": @"Language and region", @"MOTION_DISABLE": @"Motion sensors" };
  NSMutableDictionary *switches = [NSMutableDictionary dictionary];
  for (NSString *variable in names) {
    switches[variable] = [self box:names[variable]];
  }
  _switches = switches;
  _sections = @[
    [self section:@"Arguments and environment" form:@[ @[ Label(@"Arguments"), [self field:_arguments lines:1] ], @[ Label(@"Environment"), [self field:_environment lines:3] ],
                                                       @[ none, Note(@"One NAME=value on each line.") ] ] says:^{ return [me saysArguments]; }],
    [self section:@"Date, clock and network" form:@[ @[ Label(@"Date"), dated ], @[ Label(@"Clock"), _clock ], @[ Label(@"Network"), _network ] ] says:^{ return [me saysClock]; }],
    [self section:@"Sound, microphone, camera" form:@[ @[ Label(@"Sound"), switches[@"AUDIO_MUTE"] ], @[ Label(@"Microphone"), _microphone ], @[ none, _micLoop ],
                                                       @[ Label(@"Camera"), _camera ], @[ none, _cameraLoop ] ] says:^{ return [me saysSound]; }],
    [self section:@"Shared with the Mac" form:@[ @[ none, switches[@"PBOARD_DISABLE"] ], @[ none, switches[@"SANDBOX"] ], @[ none, switches[@"DOCPICKER_DISABLE"] ],
                                                 @[ none, switches[@"DRAG_DISABLE"] ], @[ none, switches[@"LOCALE_DISABLE"] ], @[ none, switches[@"MOTION_DISABLE"] ] ]
             says:^{ return [me saysShared]; }],
  ];

  NSStackView *all = [NSStackView stackViewWithViews:@[ title, _form ]];
  all.orientation = NSUserInterfaceLayoutOrientationVertical;
  all.alignment = NSLayoutAttributeLeading;
  all.spacing = 14;
  all.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
  for (SRRunSection *section in _sections) {
    NSStackView *line = [NSStackView new];
    [line addView:section.button inGravity:NSStackViewGravityLeading];
    [line addView:section.summary inGravity:NSStackViewGravityTrailing];
    [all addArrangedSubview:line];
    [all addArrangedSubview:section.form];
    [line.widthAnchor constraintEqualToConstant:kWidth].active = YES;
  }
  _go = SRBlockButton(@"Run", ^{
    [me go];
  });
  NSButton *cancel = SRBlockButton(@"Cancel", ^{
    [me close];
  });
  _go.keyEquivalent = @"\r";
  cancel.keyEquivalent = @"\e";
  NSStackView *buttons = [NSStackView new];
  [buttons addView:SRBlockButton(@"Restore Defaults", ^{
    [me restore];
  }) inGravity:NSStackViewGravityLeading];
  for (NSButton *button in @[ cancel, _go ]) {
    [buttons addView:button inGravity:NSStackViewGravityTrailing];
  }
  [all addArrangedSubview:buttons];
  [buttons.widthAnchor constraintEqualToConstant:kWidth].active = YES;
  _window.contentView = all;
  _window.initialFirstResponder = _build;
}

// ---------------------------------------------------------------- what it shows
- (void)fill {
  [_build removeAllItems];
  for (SRBuild *b in _builds) {
    NSString *more = b.configuration ? [@" · " stringByAppendingString:b.configuration] : @"";
    Add(_build, [NSString stringWithFormat:@"%@ · %@%@", b.place, SRDescribeDate(b.built), more], b).toolTip = b.path;
  }
  Select(_build, _run.build);
  [_profile removeAllItems];
  Add(_profile, @"Default", nil);
  if (_own) {
    for (NSString *name in [SREnvironment profilesForIdentifier:_run.build.identifier]) {
      if (![name isEqual:@"default"]) {
        Add(_profile, name, name);
      }
    }
  }
  if (_run.profile && [_profile indexOfItemWithRepresentedObject:_run.profile] < 0) {
    Add(_profile, _run.profile, _run.profile);
  }
  [_profile.menu addItem:NSMenuItem.separatorItem];
  Add(_profile, @"New Profile…", @YES);
  Select(_profile, _run.profile);
  _profile.enabled = _own;
  [_start removeAllItems];
  Add(_start, @"Data As It Is", nil);
  Add(_start, @"No Data", @YES);
  if (_own) {
    for (NSDictionary *state in SRSavedStates(_run.build.identifier)) {
      Add(_start, [NSString stringWithFormat:@"%@ (from %@, %@)", state[@"name"], ShownProfile(state[@"profile"]), SRDescribeDate(state[@"savedAt"])], state[@"name"]);
    }
  }
  _start.enabled = _own;
  Select(_start, _run.empty ? @YES : _run.state);
  [self fillOptions];
}
- (void)fillOptions {
  NSArray<SRAppInfo *> *watch = _run.build.app.watchApps;
  [self row:_watchApp shown:watch.count];
  BOOL canWatch = [SREnvironment defaultRuntimeForPlatform:SRPlatformWatchOS] != nil;
  _watchApp.title = canWatch ? [@"Also run " stringByAppendingString:watch.firstObject.name ?: @""] : @"Needs a watchOS Simulator runtime from Xcode";
  _watchApp.enabled = canWatch;
  _watchApp.state = canWatch && _options.watchApp;
  _arguments.string = _options.arguments;
  _environment.string = _options.environment;
  NSString *date = _options.variables[@"CLOCK_DATE"];
  _dated.state = date != nil;
  if (date) {
    _date.dateValue = [NSDate dateWithTimeIntervalSince1970:date.doubleValue];
  }
  Select(_clock, _options.variables[@"CLOCK_RATE"]);
  Select(_network, _options.variables[@"NETWORK_CONDITIONS"]);
  for (NSString *variable in _switches) {
    _switches[variable].state = !_options.variables[variable];
  }
  _micLoop.state = _options.variables[@"AUDIO_INPUT_LOOP"] != nil;
  _cameraLoop.state = _options.variables[@"CAMERA_INPUT_LOOP"] != nil;
  [self fillSystems];
  [self fillMicrophone];
  [self fillCamera];
  [self update];
}
- (void)fillSystems {
  SRPlatform platform = _run.build.app.platform;
  [_system removeAllItems];
  SRRuntime *own = [SREnvironment defaultRuntimeForPlatform:platform];
  Add(_system, own ? [NSString stringWithFormat:@"%@ (Default)", own.name] : @"None Installed", nil);
  for (SRRuntime *runtime in [SREnvironment installedRuntimesForPlatform:platform]) {
    Add(_system, runtime.name, runtime.build);
  }
  if (_options.runtime && [_system indexOfItemWithRepresentedObject:_options.runtime] < 0) {
    Add(_system, [NSString stringWithFormat:@"%@ %@ (Not Installed)", platform, _options.runtime], _options.runtime).tag = kMissing;
  }
  Select(_system, _options.runtime);
  [self fillDevices];
}
- (void)fillDevices {
  SRRuntime *runtime = _options.runtime ? [SREnvironment installedRuntimeWithBuild:_options.runtime] : [SREnvironment defaultRuntimeForPlatform:_run.build.app.platform];
  SRDeviceType *own = [SREnvironment defaultDeviceTypeForRuntime:runtime];
  [_device removeAllItems];
  Add(_device, own ? [NSString stringWithFormat:@"%@ (Default)", own.name] : @"Default", nil);
  for (SRDeviceType *device in [SREnvironment deviceTypesForRuntime:runtime]) {
    Add(_device, device.name, device.identifier);
  }
  if (_options.device && [_device indexOfItemWithRepresentedObject:_options.device] < 0) {
    Add(_device, [NSString stringWithFormat:@"%@ (Not on This System)", [_options.device componentsSeparatedByString:@"."].lastObject], _options.device).tag = kMissing;
  }
  Select(_device, _options.device);
}
static BOOL IsFile(NSString *input) {
  return input && ![@[ @"mac", @"system" ] containsObject:input] && ![input hasPrefix:@"mac:"];
}
static void AddFile(NSPopUpButton *menu, NSString *input) {
  [menu.menu addItem:NSMenuItem.separatorItem];
  if (IsFile(input)) {
    BOOL there = [NSFileManager.defaultManager fileExistsAtPath:input];
    Add(menu, [NSString stringWithFormat:there ? @"%@" : @"%@ (Missing)", input.lastPathComponent], input).toolTip = input;
  }
  Add(menu, @"Choose File…", @YES);
}
- (void)fillMicrophone {
  NSString *input = _options.variables[@"AUDIO_INPUT"];
  [_microphone removeAllItems];
  Add(_microphone, @"The Mac’s Microphone", nil);
  Add(_microphone, @"What the Mac Plays", @"system");
  AddFile(_microphone, input);
  Select(_microphone, input);
}
- (void)fillCamera {
  NSString *input = _options.variables[@"CAMERA_INPUT"];
  [_camera removeAllItems];
  Add(_camera, @"The Mac’s Camera", nil);
  NSArray *cameras = [SRCameraHost macCameras];
  for (NSDictionary *camera in cameras.count > 1 ? cameras : @[]) {
    Add(_camera, camera[@"name"], [@"mac:" stringByAppendingString:camera[@"id"]]);
  }
  if ([input hasPrefix:@"mac:"] && [_camera indexOfItemWithRepresentedObject:input] < 0) {
    Add(_camera, @"A Camera That Isn’t Connected", input);
  }
  AddFile(_camera, input);
  if (_options.variables[@"CAMERA_DISABLE"]) {
    input = @"";
  }
  Add(_camera, @"No Camera", @"");
  Select(_camera, input);
}

- (NSString *)saysArguments {
  NSUInteger set = _options.words.count + _options.lines.count;
  return set ? [NSString stringWithFormat:@"%lu set", (unsigned long)set] : @"none";
}
- (NSString *)saysClock {
  NSMutableArray *set = [NSMutableArray array];
  if (_options.variables[@"CLOCK_DATE"]) {
    [set addObject:SRDescribeDate(_date.dateValue)];
  }
  for (NSPopUpButton *menu in @[ _clock, _network ]) {
    if (menu.selectedItem.representedObject) {
      [set addObject:menu.selectedItem.title.lowercaseString];
    }
  }
  return set.count ? [set componentsJoinedByString:@", "] : @"as the Mac";
}
- (NSString *)saysSound {
  NSMutableArray *set = [NSMutableArray array];
  if (_options.variables[@"AUDIO_MUTE"]) {
    [set addObject:@"muted"];
  }
  for (NSPopUpButton *menu in @[ _microphone, _camera ]) {
    id value = menu.selectedItem.representedObject;
    if (value) {
      [set addObject:IsFile(value) && [value length] ? menu.selectedItem.title : menu.selectedItem.title.lowercaseString];
    }
  }
  return set.count ? [set componentsJoinedByString:@", "] : @"as the Mac";
}
- (NSString *)saysShared {
  NSMutableArray *on = [NSMutableArray array], *off = [NSMutableArray array];
  for (NSString *variable in @[ @"PBOARD_DISABLE", @"SANDBOX", @"DOCPICKER_DISABLE", @"DRAG_DISABLE", @"LOCALE_DISABLE", @"MOTION_DISABLE" ]) {
    [_options.variables[variable] ? off : on addObject:_switches[variable].title.lowercaseString];
  }
  return !on.count ? @"nothing" : !off.count ? @"everything" : off.count <= 2 ? [@"all but " stringByAppendingString:[off componentsJoinedByString:@" and "]] : [on componentsJoinedByString:@", "];
}
- (BOOL)isNew {
  return [_profile.selectedItem.representedObject isEqual:@YES];
}
- (BOOL)replaced {   // the run it is about ends
  return _replaces && !self.isNew && [SREnvironment profile:_run.profile isProfile:_replacedProfile];
}
- (NSDictionary *)inUse {
  for (NSDictionary *other in self.isNew ? @[] : _running) {
    if ([other[@"bundleID"] isEqual:_run.build.app.bundleIdentifier] && [SREnvironment profile:other[@"profile"] isProfile:_run.profile] && ![other[@"launchID"] isEqual:_replaces]) {
      return other;
    }
  }
  return nil;
}
- (NSString *)problem {
  if (_options.problem) {
    return [NSString stringWithFormat:@"“%@” isn’t NAME=value.", _options.problem];
  }
  if (_device.selectedItem.tag || _system.selectedItem.tag) {
    return [NSString stringWithFormat:@"The app can’t run there: %@.", _system.selectedItem.tag ? _system.titleOfSelectedItem : _device.titleOfSelectedItem];
  }
  if (_protocol < 3 && _start.selectedItem.representedObject) {
    return @"An older SimRun is still running, which can only start the app with its data as it is.";
  }
  if (!self.isNew) {
    return nil;
  }
  NSString *name = _name.stringValue;
  return !name.length ? @"The profile needs a name." : [SREnvironment problemWithProfileName:name]
      ?: [name.lowercaseString isEqual:@"default"] || IsTaken(name, _run.build.identifier) ? @"There is such a profile already." : nil;
}
- (void)row:(NSView *)view shown:(BOOL)shown {
  [_form cellForView:view].row.hidden = !shown;
}
- (void)update {
  NSDictionary *inUse = self.inUse;
  BOOL opens = inUse && !_start.selectedItem.representedObject;
  NSString *problem = self.problem;
  [self row:_name shown:self.isNew];
  _date.enabled = _dated.state;
  _micLoop.enabled = IsFile(_options.variables[@"AUDIO_INPUT"]);
  _cameraLoop.enabled = IsFile(_options.variables[@"CAMERA_INPUT"]);
  _message.stringValue = problem ?: opens ? @"The app runs in this profile already. A profile has one run at a time." : @"";
  _message.textColor = problem ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
  [self row:_message shown:_message.stringValue.length];
  _go.title = opens ? @"Open the Running One" : self.replaced ? @"Relaunch" : @"Run";
  _go.enabled = !problem || opens;
  [self row:_new shown:opens];
  _new.enabled = !problem && _own;
  for (SRRunSection *section in _sections) {
    section.summary.stringValue = section.says();
    section.button.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", section.title, section.summary.stringValue];
  }
  [self fit];
}
- (void)fit {
  NSSize size = _window.contentView.fittingSize;
  NSRect frame = [_window frameRectForContentRect:(NSRect){ NSZeroPoint, size }];
  frame.origin = NSMakePoint(NSMinX(_window.frame), NSMaxY(_window.frame) - NSHeight(frame));
  if (!NSEqualRects(frame, _window.frame)) {
    [_window setFrame:frame display:YES];
  }
}
- (void)toggle:(NSButton *)sender {
  for (SRRunSection *section in _sections) {
    BOOL shown = section.button == sender && section.form.hidden;
    section.form.hidden = !shown;
    section.button.image = [NSImage imageWithSystemSymbolName:shown ? @"chevron.down" : @"chevron.right" accessibilityDescription:nil];
  }
  [self fit];
}

// ---------------------------------------------------------------- what the person does
- (void)set:(NSString *)variable to:(NSString *)value {
  _options.variables[variable] = value;
}
- (void)changed:(NSControl *)sender {
  id value = [sender isKindOfClass:NSPopUpButton.class] ? ((NSPopUpButton *)sender).selectedItem.representedObject : nil;
  if (sender == _build) {
    _run.build = value;
    [self fillOptions];
    return;
  }
  if (sender == _profile && !self.isNew) {
    _run.profile = value;
    _options = [SRRunOptions optionsFor:_run.build.identifier profile:value];
    [self fillOptions];
    return;
  }
  if (sender == _profile) {
    [self update];
    [_window makeFirstResponder:_name];
    return;
  }
  if (sender == _system) {
    _options.runtime = value;
    [self fillDevices];
  } else if (sender == _device) {
    _options.device = value;
  } else if (sender == _watchApp) {
    _options.watchApp = _watchApp.state;
  } else if (sender == _microphone || sender == _camera) {
    BOOL camera = sender == _camera;
    if ([value isEqual:@YES]) {
      [self chooseFor:camera];
      return;
    }
    if (camera) {
      [self set:@"CAMERA_DISABLE" to:[value isEqual:@""] ? @"1" : nil];
      value = [value isEqual:@""] ? nil : value;
    }
    [self set:camera ? @"CAMERA_INPUT" : @"AUDIO_INPUT" to:value];
  }
  [self set:@"CLOCK_DATE" to:_dated.state ? [NSString stringWithFormat:@"%.0f", _date.dateValue.timeIntervalSince1970] : nil];
  [self set:@"CLOCK_RATE" to:_clock.selectedItem.representedObject];
  [self set:@"NETWORK_CONDITIONS" to:_network.selectedItem.representedObject];
  [self set:@"AUDIO_INPUT_LOOP" to:_micLoop.state && IsFile(_options.variables[@"AUDIO_INPUT"]) ? @"1" : nil];
  [self set:@"CAMERA_INPUT_LOOP" to:_cameraLoop.state && IsFile(_options.variables[@"CAMERA_INPUT"]) ? @"1" : nil];
  for (NSString *variable in _switches) {
    [self set:variable to:_switches[variable].state ? nil : @"1"];
  }
  [self update];
}
- (void)chooseFor:(BOOL)camera {
  NSString *variable = camera ? @"CAMERA_INPUT" : @"AUDIO_INPUT", *input = _options.variables[variable];
  NSOpenPanel *panel = [NSOpenPanel openPanel];
  panel.allowedContentTypes = camera ? @[ UTTypeImage, UTTypeMovie ] : @[ UTTypeAudio ];
  panel.message = camera ? @"The app’s camera sees this picture or video." : @"The app records this sound, from its start each time.";
  if (IsFile(input)) {
    panel.directoryURL = [NSURL fileURLWithPath:input.stringByDeletingLastPathComponent];
  }
  [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
    if (response == NSModalResponseOK && panel.URL) {
      [self set:variable to:panel.URL.path];
      if (camera) {
        [self set:@"CAMERA_DISABLE" to:nil];
      }
    }
    [self fillMicrophone];
    [self fillCamera];
    [self update];
  }];
}
- (void)textDidChange:(NSNotification *)n {
  _options.arguments = _arguments.string;
  _options.environment = _environment.string;
  [self update];
}
- (void)controlTextDidChange:(NSNotification *)n {
  [self update];
}
- (void)restore {
  _options = [SRRunOptions new];
  Select(_start, nil);
  [self fillOptions];
}

// ---------------------------------------------------------------- the runs there are
- (void)ask {
  NSString *socket = _run.socket ?: SROwnSocket();
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSDictionary *list = SRAskServer(socket, @{ @"action": @"list" }, 3);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_running = list[@"instances"];
      self->_protocol = list[@"instances"] ? [list[@"protocol"] intValue] : SIMRUND_PROTOCOL;   // none runs: ours will
      [self update];
    });
  });
}
- (void)windowDidBecomeKey:(NSNotification *)n {
  [self ask];
}
- (void)goInNew {
  [self startIn:FreeProfile(_run.build.identifier)];
}
- (void)go {
  NSDictionary *inUse = self.inUse;
  if (inUse && !_start.selectedItem.representedObject) {
    [_run open:inUse[@"launchID"]];
    [self close];
    return;
  }
  [self startIn:self.isNew ? _name.stringValue : _run.profile];
}
- (void)startIn:(NSString *)profile {
  id data = _start.selectedItem.representedObject;
  _run.profile = profile;
  _run.empty = [data isEqual:@YES];
  _run.state = [data isKindOfClass:NSString.class] ? data : nil;
  _run.options = _options;
  _run.replaces = [SREnvironment profile:_run.profile isProfile:_replacedProfile] ? _replaces : nil;
  SRStartOnceAgreed(_run, _window, ^(BOOL starts) {
    if (starts) {
      if (self->_own) {
        [self->_options keepFor:self->_run.build.identifier profile:self->_run.profile];
      }
      [self close];
    }
  });
}
- (void)close {
  if (_parent) {
    [_parent endSheet:_window];
    [self closed];
  } else {
    [_window close];
  }
}
- (void)windowWillClose:(NSNotification *)n {
  [self closed];
}
- (void)closed {
  dispatch_block_t done = _done;
  _done = nil;
  [_window orderOut:nil];
  [shown removeObject:self];
  if (done) {
    done();
  }
}
@end
