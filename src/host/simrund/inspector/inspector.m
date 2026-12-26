// inspector.m — see inspector.h.
#import "inspector.h"
#import "device/environment.h"
#import "session/stateview.h"

static const CGFloat kGap = 8, kWidth = 320, kMostWidth = 700;
static NSString *const kWidthKey = @"SRInspectorWidth";

CGFloat SRInspectorSide(NSRect window, CGFloat width, NSRect area) {
  CGFloat right = NSMaxX(window) + kGap, left = NSMinX(window) - kGap - width;
  return right + width <= NSMaxX(area) ? right : left >= NSMinX(area) ? left : NAN;
}

@interface SRInspectorClip : NSClipView @end
@implementation SRInspectorClip
- (BOOL)isFlipped {
  return YES;
}
@end

@implementation SRInspectorTabView
- (BOOL)scrolls {
  return NO;
}
@end

const CGFloat SRInspectorMargin = 20;
NSTextField *SRInspectorLabel(NSString *text, CGFloat size, NSColor *color) {
  NSTextField *l = [NSTextField labelWithString:text];
  l.font = [NSFont systemFontOfSize:size];
  l.textColor = color;
  l.lineBreakMode = NSLineBreakByTruncatingTail;
  return l;
}
NSTextField *SRInspectorNote(NSString *text) {
  NSTextField *l = [NSTextField wrappingLabelWithString:text];
  l.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
  l.textColor = NSColor.secondaryLabelColor;
  l.selectable = NO;
  [l setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  return l;
}
NSTextField *SRInspectorHeading(NSString *text) {
  NSTextField *l = SRInspectorLabel(text, 11, NSColor.secondaryLabelColor);
  l.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
  return l;
}
NSStackView *SRInspectorLine(NSArray<NSView *> *views) {
  NSStackView *line = [NSStackView stackViewWithViews:views];
  line.edgeInsets = NSEdgeInsetsMake(0, SRInspectorMargin, 0, SRInspectorMargin);
  return line;
}

static SRInspectorTab gLast;

@implementation SRInspector {
  NSDictionary *_given, *_put;   // the window's place: before it had to make room, and since
  BOOL _placing;
  NSSegmentedControl *_choice;
  NSStackView *_head, *_banner;
  NSTextField *_why;
  NSButton *_takeOver;
  NSScrollView *_scroll;
}

- (instancetype)initWithTabs:(NSArray<SRInspectorTabView *> *)tabs {
  CGFloat width = MAX(kWidth, MIN(kMostWidth, [SRDefaults() doubleForKey:kWidthKey]));
  if (!(self = [super initWithContentRect:NSMakeRect(0, 0, width, 400)
                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView | NSWindowStyleMaskResizable
                                  backing:NSBackingStoreBuffered defer:YES])) {
    return nil;
  }
  _tabs = tabs;
  self.titleVisibility = NSWindowTitleHidden;
  self.titlebarAppearsTransparent = YES;
  for (NSNumber *button in @[ @(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton) ]) {
    [self standardWindowButton:button.unsignedIntegerValue].hidden = YES;
  }
  self.movable = NO;
  self.releasedWhenClosed = NO;
  self.hidesOnDeactivate = NO;
  self.becomesKeyOnlyIfNeeded = YES;
  self.animationBehavior = NSWindowAnimationBehaviorNone;
  NSVisualEffectView *material = [NSVisualEffectView new];
  material.material = NSVisualEffectMaterialSidebar;
  material.state = NSVisualEffectStateActive;
  _choice = [NSSegmentedControl segmentedControlWithLabels:@[ @"Conditions", @"Layers", @"Data", @"Log" ] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(chose:)];
  _choice.segmentDistribution = NSSegmentDistributionFill;
  _choice.accessibilityLabel = @"Inspector";
  [_choice setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  _why = SRInspectorNote(@"");
  _why.font = [NSFont systemFontOfSize:13];
  __weak SRInspector *weakSelf = self;
  _takeOver = SRBlockButton(@"Take Over", ^{
    weakSelf.onTakeOver();
  });
  _banner = [NSStackView stackViewWithViews:@[ _why, _takeOver ]];
  _banner.hidden = YES;
  _head = [NSStackView stackViewWithViews:@[ _choice, _banner ]];
  _head.orientation = NSUserInterfaceLayoutOrientationVertical;
  _head.alignment = NSLayoutAttributeLeading;
  _head.spacing = 12;
  _head.edgeInsets = NSEdgeInsetsMake(14, SRInspectorMargin, 0, SRInspectorMargin);
  _head.translatesAutoresizingMaskIntoConstraints = NO;
  _scroll = [NSScrollView new];
  _scroll.contentView = [SRInspectorClip new];
  _scroll.drawsBackground = NO;
  _scroll.hasVerticalScroller = YES;
  _scroll.autohidesScrollers = YES;
  _scroll.automaticallyAdjustsContentInsets = NO;
  _scroll.translatesAutoresizingMaskIntoConstraints = NO;
  [material addSubview:_head];
  [material addSubview:_scroll];
  [NSLayoutConstraint activateConstraints:@[
    [_head.topAnchor constraintEqualToAnchor:material.topAnchor], [_head.leadingAnchor constraintEqualToAnchor:material.leadingAnchor],
    [_head.trailingAnchor constraintEqualToAnchor:material.trailingAnchor], [_choice.widthAnchor constraintEqualToAnchor:_head.widthAnchor constant:-2 * SRInspectorMargin],
    [_banner.widthAnchor constraintEqualToAnchor:_choice.widthAnchor],
    [_scroll.topAnchor constraintEqualToAnchor:_head.bottomAnchor], [_scroll.bottomAnchor constraintEqualToAnchor:material.bottomAnchor],
    [_scroll.leadingAnchor constraintEqualToAnchor:material.leadingAnchor], [_scroll.trailingAnchor constraintEqualToAnchor:material.trailingAnchor],
  ]];
  self.contentView = material;
  self.shows = gLast;
  return self;
}

// ---------------------------------------------------------------- the tabs
- (void)setShows:(SRInspectorTab)tab {
  _tabs[(NSUInteger)_shows].shown = NO;
  _shows = gLast = tab;
  _choice.selectedSegment = tab;
  self.title = [_choice labelForSegment:tab];
  SRInspectorTabView *view = _tabs[(NSUInteger)tab];
  view.translatesAutoresizingMaskIntoConstraints = NO;
  _scroll.documentView = view;
  NSClipView *clip = _scroll.contentView;
  [NSLayoutConstraint activateConstraints:@[
    [view.topAnchor constraintEqualToAnchor:clip.topAnchor], [view.leadingAnchor constraintEqualToAnchor:clip.leadingAnchor],
    [view.trailingAnchor constraintEqualToAnchor:clip.trailingAnchor],
  ]];
  [view.heightAnchor constraintGreaterThanOrEqualToAnchor:clip.heightAnchor].active = view.scrolls;
  if (self.onTab) {
    self.onTab();
  }
  _tabs[(NSUInteger)tab].shown = self.window != nil;
  [self place];
}
- (void)chose:(id)sender {
  self.shows = _choice.selectedSegment;
}
- (void)say:(NSString *)why looking:(BOOL)looking {
  _why.stringValue = why ?: @"";
  _takeOver.hidden = !looking;
  _banner.hidden = !why;
}

- (SRMirrorWindow *)window {
  return (SRMirrorWindow *)self.parentWindow;
}
- (void)attachTo:(SRMirrorWindow *)window {
  if (!window) {
    return;
  }
  [self leave];
  [window addChildWindow:self ordered:NSWindowAbove];
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserver:self selector:@selector(place) name:NSWindowDidResizeNotification object:window];
  [center addObserver:self selector:@selector(moved) name:NSWindowDidMoveNotification object:window];
  _tabs[(NSUInteger)_shows].shown = YES;
  [self place];
}
- (void)leave {
  [NSObject cancelPreviousPerformRequestsWithTarget:self];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  [self.window removeChildWindow:self];
}
- (void)detach {
  _tabs[(NSUInteger)_shows].shown = NO;
  SRMirrorWindow *window = self.window;
  [self leave];
  [self orderOut:nil];
  if (_given && [_put isEqual:[self placeOf:window]]) {   // nobody has moved it since
    window.scale = [_given[@"scale"] doubleValue];
    [window setScreenTopLeft:NSMakePoint([_given[@"x"] doubleValue], [_given[@"top"] doubleValue])];
  }
  _given = _put = nil;
}

// ---------------------------------------------------------------- where it is
- (NSDictionary *)placeOf:(SRMirrorWindow *)window {
  NSRect screen = window.screenFrame;
  return @{ @"x": @(round(NSMinX(screen))), @"top": @(round(NSMaxY(screen))), @"scale": @(round(window.scale * 1000) / 1000) };
}
- (void)moved {   // it follows by itself, and changes sides once the window has been let go
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(settle) object:nil];
  [self performSelector:@selector(settle) withObject:nil afterDelay:0.15];
}
- (void)settle {
  if (NSEvent.pressedMouseButtons) {
    [self moved];
  } else {
    [self place];
  }
}
- (void)place {
  SRMirrorWindow *window = self.window;
  if (!window || _placing || window.miniaturized) {
    return;
  }
  _placing = YES;
  NSRect area = (window.screen ?: NSScreen.mainScreen).visibleFrame;
  CGFloat width = NSWidth(self.frame), x = SRInspectorSide(window.frame, width, area);
  if (isnan(x) && !window.inLiveResize) {
    _given = [_put isEqual:[self placeOf:window]] ? _given : [self placeOf:window];   // a place that a person has given it since counts
    NSRect room = area;
    room.size.width -= width + kGap;
    window.scale = MIN(window.scale, [window maxScaleIn:room]);
    [window setFrameOrigin:NSMakePoint(MAX(NSMinX(area), MIN(NSMinX(window.frame), NSMaxX(room) - NSWidth(window.frame))), NSMinY(window.frame))];
    _put = [self placeOf:window];
    x = NSMaxX(window.frame) + kGap;
  }
  SRInspectorTabView *view = _tabs[(NSUInteger)_shows];
  _why.preferredMaxLayoutWidth = width - 2 * SRInspectorMargin - (_takeOver.hidden ? 0 : _takeOver.fittingSize.width + _banner.spacing);
  [self layoutIfNeeded];   // a text is as high as it wraps in its width
  CGFloat height = ceil(_head.fittingSize.height + view.fittingSize.height);
  height = MIN(view.scrolls ? MAX(height, NSHeight(window.frame)) : height, NSHeight(area));
  self.contentMinSize = NSMakeSize(kWidth, height);
  self.contentMaxSize = NSMakeSize(kMostWidth, height);
  [self setFrame:NSMakeRect(isnan(x) ? NSMaxX(window.frame) + kGap : x, MAX(NSMinY(area), NSMaxY(window.frame) - height), width, height) display:YES];
  _placing = NO;
}
- (void)viewDidEndLiveResize {
  [SRDefaults() setDouble:NSWidth(self.frame) forKey:kWidthKey];
  [self place];
}

// ---------------------------------------------------------------- one with its window
- (BOOL)canBecomeKeyWindow {
  return YES;
}
- (BOOL)canBecomeMainWindow {
  return NO;
}
- (void)performClose:(id)sender {
  [self.window performClose:sender];
}
- (void)performMiniaturize:(id)sender {
  [self.window performMiniaturize:sender];
}
- (void)cancelOperation:(id)sender {
  [self.window makeKeyWindow];
}
@end
