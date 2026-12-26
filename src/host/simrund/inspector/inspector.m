// inspector.m — see inspector.h.
#import "inspector.h"
#import "device/environment.h"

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

@implementation SRInspector {
  NSDictionary *_given, *_put;   // the window's place: before it had to make room, and since
  BOOL _placing;
}

- (instancetype)initWithView:(NSView *)view title:(NSString *)title {
  CGFloat width = MAX(kWidth, MIN(kMostWidth, [SRDefaults() doubleForKey:kWidthKey]));
  if (!(self = [super initWithContentRect:NSMakeRect(0, 0, width, 400)
                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView | NSWindowStyleMaskResizable
                                  backing:NSBackingStoreBuffered defer:YES])) {
    return nil;
  }
  _view = view;
  self.title = title;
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
  NSScrollView *scroll = [NSScrollView new];
  scroll.contentView = [SRInspectorClip new];
  scroll.drawsBackground = NO;
  scroll.hasVerticalScroller = YES;
  scroll.automaticallyAdjustsContentInsets = NO;
  scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  scroll.documentView = view;
  view.translatesAutoresizingMaskIntoConstraints = NO;
  [NSLayoutConstraint activateConstraints:@[
    [view.topAnchor constraintEqualToAnchor:scroll.contentView.topAnchor], [view.leadingAnchor constraintEqualToAnchor:scroll.contentView.leadingAnchor],
    [view.trailingAnchor constraintEqualToAnchor:scroll.contentView.trailingAnchor],
  ]];
  [material addSubview:scroll];
  self.contentView = material;
  return self;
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
  [self place];
}
- (void)leave {
  [NSObject cancelPreviousPerformRequestsWithTarget:self];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  [self.window removeChildWindow:self];
}
- (void)detach {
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
  CGFloat height = MIN(ceil(_view.fittingSize.height), NSHeight(area));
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
