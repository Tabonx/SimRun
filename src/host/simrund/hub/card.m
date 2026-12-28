// card.m — see card.h.
#import "card.h"
#import <QuartzCore/QuartzCore.h>
#import "running/running.h"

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
// ---------------------------------------------------------------- one app or simulator
// The screen, whatever its shape, on a background of its own, so that it stands out in light and dark.
@interface SRScreenView : NSView
@property(nonatomic) CGImageRef picture;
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
    [CATransaction begin];
    CATransaction.disableActions = YES;
    _screen.contents = (__bridge id)picture;
    [CATransaction commit];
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
  _screen.cornerRadius = MIN(size.width, size.height) * (shape < 0.6 || shape > 1.6 ? 0.1 : 0.03); // a phone's, or an iPad's
  _screen.contentsScale = self.window.backingScaleFactor ?: 2;
  [CATransaction commit];
}
@end

@interface SRRunBox : NSBox
@property(copy) dispatch_block_t open, selectRun;
@end
@implementation SRRunBox
- (BOOL)accessibilityPerformPress {
  _selectRun();
  return YES;
}
- (NSArray *)accessibilityChildren {
  return @[];
}
- (void)mouseDown:(NSEvent *)event {
  if (event.clickCount == 2 && _open) {
    _open();
  } else {
    [super mouseDown:event];
  }
}
- (NSView *)hitTest:(NSPoint)point {
  return [super hitTest:point] ? self : nil;
}
@end

@implementation SRHubCard {
  SRRunBox *_box;
  SRScreenView *_screen;
  NSTextField *_noPicture, *_name, *_subtitle, *_status;
  NSImageView *_symbol;
  NSProgressIndicator *_spinner;
  NSString *_picturePath;
}
- (void)loadView {
  _box = [[SRRunBox alloc] initWithFrame:NSMakeRect(0, 0, 132, 228)];
  _box.boxType = NSBoxCustom;
  _box.titlePosition = NSNoTitle;
  _box.cornerRadius = 12;
  _box.contentViewMargins = NSZeroSize;
  _box.accessibilityElement = YES;
  _box.accessibilityRole = NSAccessibilityGroupRole;
  _screen = [[SRScreenView alloc] initWithFrame:NSMakeRect(7, 58, 118, 162)];
  _noPicture = Label([NSFont systemFontOfSize:11], NSColor.secondaryLabelColor);
  _noPicture.frame = NSMakeRect(6, 105, 120, 48);
  _noPicture.maximumNumberOfLines = 3;
  _noPicture.lineBreakMode = NSLineBreakByWordWrapping;
  _name = Label([NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSColor.labelColor);
  _name.frame = NSMakeRect(4, 36, 124, 17);
  _name.lineBreakMode = NSLineBreakByTruncatingMiddle;
  _subtitle = Label([NSFont systemFontOfSize:11], NSColor.secondaryLabelColor);
  _subtitle.frame = NSMakeRect(4, 22, 124, 14);
  _status = Label([NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular], NSColor.secondaryLabelColor);
  _symbol = [NSImageView new];
  _spinner = [NSProgressIndicator new];
  _spinner.style = NSProgressIndicatorStyleSpinning;
  _spinner.controlSize = NSControlSizeMini;
  _spinner.displayedWhenStopped = NO;
  for (NSTextField *l in @[ _noPicture, _name, _subtitle ]) {
    l.alignment = NSTextAlignmentCenter;
  }
  for (NSView *view in @[ _screen, _noPicture, _name, _subtitle, _symbol, _spinner, _status ]) {
    view.accessibilityElement = NO;
    [_box.contentView addSubview:view];
  }
  self.view = _box;
  [self setSelected:self.selected];
}
- (void)setSelected:(BOOL)selected {
  [super setSelected:selected];
  _box.accessibilitySelected = selected;
  _box.borderWidth = 2;
  _box.borderColor = selected ? NSColor.controlAccentColor : NSColor.clearColor;
  _box.fillColor = selected ? [NSColor.controlAccentColor colorWithAlphaComponent:0.18] : NSColor.clearColor;
}
static NSAccessibilityCustomAction *Action(NSString *title, dispatch_block_t block) {
  return [[NSAccessibilityCustomAction alloc] initWithName:title
                                                   handler:^BOOL(void) {
                                                     block();
                                                     return YES;
                                                   }];
}
- (void)show:(SRThing *)t among:(NSArray *)runs select:(dispatch_block_t)selectRun open:(dispatch_block_t)open quit:(dispatch_block_t)quit {
  _thing = t;
  BOOL ended = t.state == SRThingEnded;
  BOOL otherVersion = !ended && !t.simulator && !t.instance;
  _box.alphaValue = !ended && !t.group.answers ? 0.55 : 1;
  if (ended && t.info[@"picture"]) {
    if (![_picturePath isEqual:t.info[@"picture"]]) {
      _picturePath = t.info[@"picture"];
      NSImage *image = [[NSImage alloc] initWithContentsOfFile:_picturePath];
      _screen.picture = [image CGImageForProposedRect:NULL context:nil hints:nil];
    }
  } else {
    _picturePath = nil;
    _screen.picture = t.picture;
  }
  Say(_noPicture, _screen.picture ? @"" : otherVersion ? @"Another version"
                                      : ended          ? @"No picture"
                                                 : t.noPicture);
  Say(_name, t.name);
  NSString *line = [t subtitleAmong:runs];
  BOOL shortenBranch = [line containsString:@" · "];
  if (shortenBranch && [line sizeWithAttributes:@{NSFontAttributeName : _subtitle.font}].width > 120) {
    NSString *suffix = [line substringFromIndex:NSMaxRange([line rangeOfString:@" · "])];
    if ([suffix sizeWithAttributes:@{NSFontAttributeName : _subtitle.font}].width > 100) {
      shortenBranch = NO;
      line = suffix;
    }
  }
  _subtitle.lineBreakMode = shortenBranch ? NSLineBreakByTruncatingHead : NSLineBreakByTruncatingMiddle;
  Say(_subtitle, line);
  NSString *symbol;
  NSColor *tint;
  Say(_status, [t statusWithSymbol:&symbol tint:&tint]);
  CGFloat width = MIN(108, ceil([_status.stringValue sizeWithAttributes:@{NSFontAttributeName : _status.font}].width) + 8);
  _status.frame = NSMakeRect(round(73 - width / 2), 6, width, 16);
  _spinner.frame = _symbol.frame = NSMakeRect(NSMinX(_status.frame) - 15, 8, 12, 12);
  _symbol.contentTintColor = tint;
  _symbol.image = symbol ? [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] : nil;
  if (symbol) {
    [_spinner stopAnimation:nil];
  } else {
    [_spinner startAnimation:nil];
  }
  NSString *owner = t.simulator ? @"" : [@"Started by " stringByAppendingString:t.ownerText];
  NSString *detail = t.problem ?: t.info[@"exit"][@"why"]  ?
                              : t.info[@"exit"][@"reason"] ?
                                                           : owner;
  _box.toolTip = [NSString stringWithFormat:@"%@\n%@\n%@", t.details, _status.stringValue, detail];
  _box.accessibilityLabel = _box.toolTip;
  _box.selectRun = selectRun;
  _box.open = t.canOpen || ended ? open : nil;
  NSMutableArray *actions = [NSMutableArray array];
  if (_box.open) {
    [actions addObject:Action(ended ? @"Show Details" : @"Open", open)];
  }
  if (t.canQuit) {
    [actions addObject:Action(t.quitTitle, quit)];
  }
  _box.accessibilityCustomActions = actions;
}
@end

@implementation SRHubHeaderView
- (void)head:(BOOL)heading {
  _label.font = heading ? [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold] : [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityGroupRole;
    _disclosure = [NSButton buttonWithTitle:@"" target:nil action:nil];
    _disclosure.bezelStyle = NSBezelStyleDisclosure;
    [_disclosure setButtonType:NSButtonTypeOnOff];
    _label = Label([NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular], NSColor.labelColor);
    _label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _action = [NSButton buttonWithTitle:@"" target:nil action:nil];
    [_action setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *stack = [NSStackView stackViewWithViews:@[ _disclosure, _label, _action ]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
      [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor
                                          constant:20],
      [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor
                                           constant:-20],
      [stack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
    ]];
  }
  return self;
}
@end
