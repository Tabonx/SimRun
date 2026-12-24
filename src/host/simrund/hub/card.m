// card.m — see card.h.
#import "card.h"
#import <QuartzCore/QuartzCore.h>
#import "running/running.h"

const CGFloat kSRCardMinWidth = 216, kSRCardHeight = 446, kSRHeaderHeight = 44;

static NSTextField *Label(NSFont *font, NSColor *color) {
  NSTextField *l = [NSTextField labelWithString:@""];
  l.font = font;
  l.textColor = color;
  l.lineBreakMode = NSLineBreakByTruncatingTail;
  [l setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  return l;
}
// Labels are laid out anew for every string they are given, also for the one they have.
static void Say(NSTextField *l, NSString *text) {
  if (![l.stringValue isEqualToString:text ?: @""]) {
    l.stringValue = text ?: @"";
  }
}
static void SayTitle(NSButton *b, NSString *title, BOOL enabled) {
  if (![b.title isEqualToString:title]) {
    b.title = title;
  }
  b.enabled = enabled;
}
static NSString *Join(NSArray<NSString *> *parts, NSString *with) {
  return [[parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:with];
}

// ---------------------------------------------------------------- one app or simulator
// The screen, whatever its shape, on a background of its own, so that it stands out in light and dark.
@interface SRScreenView : NSView
@property (nonatomic) CGImageRef picture;
@end
@implementation SRScreenView {
  CALayer *_screen;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    _screen = [CALayer layer];
    _screen.contentsGravity = kCAGravityResizeAspect;
    _screen.cornerCurve = kCACornerCurveContinuous;
    _screen.masksToBounds = YES;
    [self.layer addSublayer:_screen];
    self.accessibilityElement = NO;
  }
  return self;
}
- (void)setPicture:(CGImageRef)picture {
  if (_screen.contents != (__bridge id)picture) {
    _screen.contents = (__bridge id)picture;
    self.needsLayout = YES;
  }
}
- (CGImageRef)picture {
  return (__bridge CGImageRef)_screen.contents;
}
- (void)layout {
  [super layout];
  CGSize size = self.picture ? CGSizeMake(CGImageGetWidth(self.picture), CGImageGetHeight(self.picture)) : CGSizeMake(1, 1), room = self.bounds.size;
  double scale = MIN(room.width / size.width, room.height / size.height);
  size = CGSizeMake(round(size.width * scale), round(size.height * scale));
  [CATransaction begin];
  CATransaction.disableActions = YES;
  _screen.frame = CGRectMake(round((room.width - size.width) / 2), round((room.height - size.height) / 2), size.width, size.height);
  double shape = size.width / size.height;
  _screen.cornerRadius = MIN(size.width, size.height) * (shape < 0.6 || shape > 1.6 ? 0.1 : 0.03);   // a phone's, or an iPad's
  _screen.contentsScale = self.window.backingScaleFactor ?: 2;
  [CATransaction commit];
}
@end

@implementation SRHubCard {
  NSBox *_box;
  SRScreenView *_screen;
  NSTextField *_noPicture, *_name, *_memory, *_status, *_what, *_who, *_where, *_runs;
  NSImageView *_dot;
  NSProgressIndicator *_spinner;
  NSStackView *_stack;
}
- (void)loadView {
  _box = [NSBox new];
  _box.boxType = NSBoxCustom;
  _box.titlePosition = NSNoTitle;
  _box.cornerRadius = 12;
  _box.borderWidth = 0;
  _box.contentViewMargins = NSZeroSize;
  _box.fillColor = NSColor.quaternarySystemFillColor;
  _screen = [SRScreenView new];
  _noPicture = Label([NSFont systemFontOfSize:12], NSColor.secondaryLabelColor);
  _noPicture.alignment = NSTextAlignmentCenter;
  _noPicture.maximumNumberOfLines = 3;
  _noPicture.lineBreakMode = NSLineBreakByWordWrapping;
  _name = Label([NSFont systemFontOfSize:14 weight:NSFontWeightSemibold], NSColor.labelColor);
  _name.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _memory = Label([NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular], NSColor.secondaryLabelColor);
  _status = Label([NSFont systemFontOfSize:12], NSColor.labelColor);
  _status.maximumNumberOfLines = 5;
  _what = Label([NSFont systemFontOfSize:12], NSColor.secondaryLabelColor);
  _who = Label([NSFont systemFontOfSize:12], NSColor.secondaryLabelColor);
  _where = Label([NSFont systemFontOfSize:12], NSColor.secondaryLabelColor);
  _where.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _runs = Label([NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular], NSColor.secondaryLabelColor);
  _dot = [NSImageView imageViewWithImage:[[NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:nil]
      imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:8 weight:NSFontWeightRegular]]];
  _dot.accessibilityElement = NO;
  _spinner = [NSProgressIndicator new];
  _spinner.style = NSProgressIndicatorStyleSpinning;
  _spinner.controlSize = NSControlSizeMini;
  _spinner.displayedWhenStopped = NO;
  _spinner.hidden = YES;
  for (NSView *v in @[ _memory, _dot ]) {
    [v setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    [v setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  }
  _open = [NSButton buttonWithTitle:@"Open" target:nil action:nil];
  _stop = [NSButton buttonWithTitle:@"Quit" target:nil action:nil];
  NSStackView *title = [NSStackView stackViewWithViews:@[ _name, _memory ]];
  title.alignment = NSLayoutAttributeFirstBaseline;
  [_name setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView *status = [NSStackView stackViewWithViews:@[ _spinner, _dot, _status ]];
  status.spacing = 5;
  NSStackView *buttons = [NSStackView stackViewWithViews:@[ _open, _stop ]];
  buttons.distribution = NSStackViewDistributionFillEqually;
  NSStackView *stack = _stack = [NSStackView stackViewWithViews:@[ _screen, title, status, _what, _who, _runs, _where, buttons ]];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = NSLayoutAttributeLeading;
  stack.spacing = 2;
  [stack setCustomSpacing:10 afterView:_screen];
  [stack setCustomSpacing:4 afterView:title];
  [stack setCustomSpacing:4 afterView:status];
  [stack setCustomSpacing:10 afterView:_where];
  for (NSView *v in @[ stack, _noPicture ]) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [_box.contentView addSubview:v];
  }
  NSView *c = _box.contentView;
  [NSLayoutConstraint activateConstraints:@[
    [stack.topAnchor constraintEqualToAnchor:c.topAnchor constant:12],
    [stack.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-12],
    [stack.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:12],
    [stack.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-12],
    [_noPicture.centerXAnchor constraintEqualToAnchor:_screen.centerXAnchor],
    [_noPicture.centerYAnchor constraintEqualToAnchor:_screen.centerYAnchor],
    [_noPicture.widthAnchor constraintLessThanOrEqualToAnchor:_screen.widthAnchor constant:-16],
  ]];
  for (NSView *v in stack.arrangedSubviews) {
    [v.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
  }
  self.view = _box;
}

- (void)setSelected:(BOOL)selected {
  [super setSelected:selected];
  _box.borderColor = NSColor.controlAccentColor;
  _box.borderWidth = selected ? 2 : 0;
}

- (void)show:(SRThing *)t in:(SRThings *)group {
  _thing = t;
  NSDictionary *info = t.info;
  BOOL stopping = t.state == SRThingStopping, ended = t.state == SRThingEnded, running = t.state == SRThingRunning;
  _screen.picture = t.picture;
  _screen.alphaValue = ended || stopping || (t.picture && t.state == SRThingBooting) ? 0.35 : 1;
  Say(_noPicture, t.noPicture);
  Say(_name, t.simulator ? info[@"name"] : info[@"title"]);
  _name.toolTip = t.simulator ? [NSString stringWithFormat:@"%@\n%@", info[@"name"], info[@"udid"]] : info[@"app"] ?: info[@"executable"];
  Say(_memory, ended || !t.memory ? @"" : SRDescribeMemory(t.memory));

  NSString *ending = t.simulator ? @"Shutting down…" : @"Quitting…", *unused = SRDescribeDuration(t.unused);
  NSString *status = t.problem                 ? t.problem
                     : ended                   ? (t.simulator ? @"Shut down" : @"Ended")
                     : t.overdue               ? (t.simulator ? @"It doesn't shut down" : @"It doesn't quit")
                     : stopping                ? ending
                     : !group.answers          ? @"Its SimRun doesn't answer"
                     : t.state == SRThingBooting ? @"Starting up…"
                     : t.usedNow || t.inUse    ? @"In use"
                     : t.simulator             ? [NSString stringWithFormat:@"No sign of use for %@", unused]
                                               : [NSString stringWithFormat:@"Unused for %@", unused];
  Say(_status, status);
  if (_what.hidden != (t.problem != nil)) {   // room to read it
    _what.hidden = _who.hidden = _where.hidden = _runs.hidden = t.problem != nil;
    _status.lineBreakMode = t.problem ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
    [_stack setCustomSpacing:t.problem ? 10 : 4 afterView:_status.superview];
  }
  BOOL wrong = t.problem || (t.overdue && !ended) || (!group.answers && running);
  _status.toolTip = t.problem ?: nil;
  _status.textColor = wrong ? NSColor.systemRedColor : NSColor.labelColor;
  _dot.contentTintColor = wrong ? NSColor.systemRedColor : ended ? NSColor.tertiaryLabelColor : t.leftBehind ? NSColor.systemOrangeColor
                          : t.usedNow || t.inUse ? NSColor.systemGreenColor : NSColor.tertiaryLabelColor;
  BOOL busyStopping = stopping && !t.overdue, busy = busyStopping || t.state == SRThingBooting;
  if (_dot.hidden != busy) {
    _dot.hidden = busy;
    _spinner.hidden = !busy;
    if (busy) {
      [_spinner startAnimation:nil];
    } else {
      [_spinner stopAnimation:nil];
    }
  }

  NSString *runtime = [info[@"runtime"] componentsSeparatedByString:@" ("].firstObject;   // without its build
  NSString *what = !t.simulator ? info[@"device"] : [info[@"apps"] count] ? [info[@"apps"] componentsJoinedByString:@", "] : @"No app";
  Say(_what, Join(@[ what ?: @"", runtime ?: @"" ], @", "));
  _what.toolTip = Join(@[ what ?: @"", info[@"runtime"] ?: @"" ], @", ");
  NSString *who = !t.simulator ? [@"Started by " stringByAppendingString:t.user ?: @"SimRun"]
                  : t.usedNow  ? [@"Used by " stringByAppendingString:t.user]
                  : t.user     ? [NSString stringWithFormat:@"Last used by %@", t.user] : @"Who booted it isn't known";
  Say(_who, who);
  // the folder of its SimRun is in the line above the cards already
  BOOL elsewhere = t.userFolder && ![t.userFolder isEqual:group.server[@"place"]];
  Say(_where, elsewhere ? SRShortFolder(t.userFolder) : info[@"profile"] ? [@"Profile " stringByAppendingString:info[@"profile"]] : @"");
  _where.toolTip = Join(@[ t.userFolder.stringByAbbreviatingWithTildeInPath ?: @"", info[@"profile"] ? [@"profile " stringByAppendingString:info[@"profile"]] : @"" ], @", ");
  // the Device Hub shows only the simulators it is asked for, so while it is open nothing can be said
  BOOL noWindow = t.simulator ? !t.mayHaveWindow : [info[@"headless"] boolValue];
  Say(_runs, ended ? @"" : Join(@[ [@"Runs " stringByAppendingString:SRDescribeDuration(-[info[@"started"] timeIntervalSinceNow])], noWindow ? @"no window" : @"" ], @", "));

  SayTitle(_open, @"Open", running && group.answers);
  _open.toolTip = t.simulator ? @"Opens it in Xcode's Device Hub, which shuts down every simulator when it quits"
                  : noWindow  ? @"Opens a window for it" : @"Brings its window to the front";
  SayTitle(_stop, t.overdue ? @"Force Quit" : t.simulator ? @"Shut Down" : @"Quit", !busyStopping && !ended);

  _box.accessibilityElement = YES;
  _box.accessibilityRole = NSAccessibilityGroupRole;
  _box.accessibilityLabel = Join(@[ _name.stringValue, status, _what.stringValue, who, _where.stringValue, _memory.stringValue, _runs.stringValue ], @", ");
  _open.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", _open.title, _name.stringValue];
  _stop.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", _stop.title, _name.stringValue];
}
@end

// ---------------------------------------------------------------- one SimRun, or the simulators
NSString *SRPlaceOf(SRThings *server) {
  if ([server.server[@"pid"] intValue] == getpid()) {
    return @"This SimRun";
  }
  NSString *place = server.server[@"place"];   // a checkout or a bundle
  return [NSString stringWithFormat:@"SimRun in %@", SRShortFolder([place.pathExtension isEqual:@"app"] ? place.stringByDeletingLastPathComponent : place)];
}

@implementation SRHubHeader {
  NSTextField *_title, *_detail;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    _title = Label([NSFont systemFontOfSize:15 weight:NSFontWeightSemibold], NSColor.labelColor);
    _title.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _detail = Label([NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular], NSColor.secondaryLabelColor);
    _stop = [NSButton buttonWithTitle:@"Quit SimRun" target:nil action:nil];
    _stop.controlSize = NSControlSizeSmall;
    [_detail setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow - 1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_stop setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *stack = [NSStackView stackViewWithViews:@[ _title, _detail, _stop ]];
    stack.alignment = NSLayoutAttributeFirstBaseline;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
      [stack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:4],
      [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:20],
      [stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-20],
    ]];
  }
  return self;
}

- (void)show:(SRThings *)group {
  _group = group;
  NSUInteger n = [group.all filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"state != %d", SRThingEnded]].count;
  BOOL mine = [group.server[@"pid"] intValue] == getpid();
  Say(_title, group.server ? SRPlaceOf(group) : @"Simulators");
  _title.toolTip = [group.server[@"place"] stringByAbbreviatingWithTildeInPath];
  NSString *apps = !group.server ? @"" : n ? [NSString stringWithFormat:@"%lu app%s", (unsigned long)n, n == 1 ? "" : "s"] : group.answers ? @"no apps" : @"";
  NSString *problem = group.overdue ? @"it doesn't quit" : group.stopping ? @"quitting…" : group.answers ? @"" : @"it doesn't answer";
  Say(_detail, Join(@[ apps, SRDescribeMemory(group.memory), problem ], @", "));
  _detail.toolTip = group.server ? @"The memory of the SimRun itself; each app has its own" : nil;
  _detail.textColor = group.overdue || !group.answers ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
  _stop.hidden = !group.server || mine;
  SayTitle(_stop, group.overdue || !group.answers ? @"Force Quit…" : @"Quit SimRun…", !group.stopping || group.overdue);
  _stop.accessibilityLabel = Join(@[ _stop.title, _title.stringValue ], @" ");
}
@end
