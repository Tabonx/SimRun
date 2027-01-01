// mirrorwindow.m — see mirrorwindow.h. Modelled on iPhone Mirroring (ScreenContinuityUI + SwiftUI's AppKitWindow):
//
//   - The window's own frame never changes when the frame around the screen hides. It is always the full chrome size: the device
//     screen plus an 8 pt margin on the sides and bottom, and on top the title strip and, in an agent's run, the control bar.
//   - What animates is the window's *shape*, set with AppKit's private -_setCornerPath:. The path clips the window,
//     its shadow and system border, and is the window server's hit-test shape: while the chrome is hidden, clicks on
//     the (invisible) margins go to whatever is behind the window.
//       hidden:  the device-screen rect, all corners c (the device's screen corner radius); with a control bar all but the strip
//       shown:   the whole frame, top corners 20 pt, bottom corners c + 8 (concentric with the screen)
//     with continuous ("squircle") corners, interpolated by a critically damped spring (response 0.28 s).
//   - The title strip fades in/out (springs 0.7 s / 0.14 s) and slides down by its height when hidden.
//   - Hover, with the frame hidden: above the screen or within 10 pt of its top shows the chrome; moving onto the content (or
//     away) hides it; the margins keep it shown.
//   - Resizable, locked to the device screen's aspect ratio: the screen (and its corner radius) scales, the chrome doesn't. The app
//     keeps rendering at its own size; the screen view maps input back to device points.
#import "mirrorwindow.h"
#import <QuartzCore/QuartzCore.h>

@interface NSWindow (SRPrivate)
- (void)_setCornerPath:(CGPathRef)path;          // window shape: clip, shadow, border, hit-testing
- (void)_setNeedsToResetDragMargins:(BOOL)reset;
@end

static const CGFloat kMargin = 8;                // chrome margin around the screen (sides and bottom)
static const CGFloat kStrip = 40;                // title strip height
static const CGFloat kBar = 26, kBarRoom = 32;   // the control bar, and with the gap below it
static const CGFloat kButton = 26, kButtonGap = 6;
static const CGFloat kTitleRoom = 110;           // with less for the title, the buttons are only in the More menu
static const CGFloat kTopRadius = 20;            // chrome top corners
static const CGFloat kStatusBarZone = 10;        // hovering this close to the top of the screen shows the chrome
static const CGFloat kLightsInset = 12, kLightsSpacing = 9;
static const CGFloat kMinScreenWidth = 180;      // smallest the device screen can be resized to

CGFloat SRDeviceCornerRadius(NSString *capabilitiesPath) {
  NSDictionary *caps = capabilitiesPath ? [NSDictionary dictionaryWithContentsOfFile:capabilitiesPath] : nil;
  NSNumber *r = caps[@"capabilities"][@"DeviceCornerRadius"];
  return [r isKindOfClass:NSNumber.class] && r.doubleValue >= 0 ? r.doubleValue : 55;   // 0: square (home button)
}

void SRAnnounce(NSWindow *window, NSString *text) {
  if (window.keyWindow) {
    NSAccessibilityPostNotificationWithUserInfo(NSApp, NSAccessibilityAnnouncementRequestedNotification,
                                                @{ NSAccessibilityAnnouncementKey: text, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh) });
  }
}

// Continuous-corner ("squircle") rounded rect with per-corner radii — the iOS/SwiftUI .continuous corner curve.
// Built in a top-left-origin space, then flipped into AppKit window coordinates (height `flipH`).
static CGPathRef CreateContinuousRect(CGRect r, CGFloat tl, CGFloat tr, CGFloat br, CGFloat bl, CGFloat flipH) {
  const CGFloat a = 1.52866483, b = 1.08849323, c = 0.86840689, d = 0.66993427, e = 0.06549600, f = 0.37282392, g = 0.16890344;
  CGFloat lim = MIN(r.size.width, r.size.height) / 2 / a;
  tl = MIN(tl, lim);
  tr = MIN(tr, lim);
  br = MIN(br, lim);
  bl = MIN(bl, lim);
  CGFloat x0 = r.origin.x, y0 = r.origin.y, x1 = x0 + r.size.width, y1 = y0 + r.size.height;
  CGMutablePathRef p = CGPathCreateMutable();
  CGAffineTransform t = CGAffineTransformMake(1, 0, 0, -1, 0, flipH);   // y down -> y up
  CGPathMoveToPoint(p, &t, x0 + a * tl, y0);
  CGPathAddLineToPoint(p, &t, x1 - a * tr, y0);
  CGPathAddCurveToPoint(p, &t, x1 - b * tr, y0, x1 - c * tr, y0, x1 - d * tr, y0 + e * tr);
  CGPathAddCurveToPoint(p, &t, x1 - f * tr, y0 + g * tr, x1 - g * tr, y0 + f * tr, x1 - e * tr, y0 + d * tr);
  CGPathAddCurveToPoint(p, &t, x1, y0 + c * tr, x1, y0 + b * tr, x1, y0 + a * tr);
  CGPathAddLineToPoint(p, &t, x1, y1 - a * br);
  CGPathAddCurveToPoint(p, &t, x1, y1 - b * br, x1, y1 - c * br, x1 - e * br, y1 - d * br);
  CGPathAddCurveToPoint(p, &t, x1 - g * br, y1 - f * br, x1 - f * br, y1 - g * br, x1 - d * br, y1 - e * br);
  CGPathAddCurveToPoint(p, &t, x1 - c * br, y1, x1 - b * br, y1, x1 - a * br, y1);
  CGPathAddLineToPoint(p, &t, x0 + a * bl, y1);
  CGPathAddCurveToPoint(p, &t, x0 + b * bl, y1, x0 + c * bl, y1, x0 + d * bl, y1 - e * bl);
  CGPathAddCurveToPoint(p, &t, x0 + f * bl, y1 - g * bl, x0 + g * bl, y1 - f * bl, x0 + e * bl, y1 - d * bl);
  CGPathAddCurveToPoint(p, &t, x0, y1 - c * bl, x0, y1 - b * bl, x0, y1 - a * bl);
  CGPathAddLineToPoint(p, &t, x0, y0 + a * tl);
  CGPathAddCurveToPoint(p, &t, x0, y0 + b * tl, x0, y0 + c * tl, x0 + e * tl, y0 + d * tl);
  CGPathAddCurveToPoint(p, &t, x0 + g * tl, y0 + f * tl, x0 + f * tl, y0 + g * tl, x0 + d * tl, y0 + e * tl);
  CGPathAddCurveToPoint(p, &t, x0 + c * tl, y0, x0 + b * tl, y0, x0 + a * tl, y0);
  CGPathCloseSubpath(p);
  return p;
}

// Spring integrated per display frame. stiffness = (2π/response)², damping = 4πζ/response (mass 1).
typedef struct {
  CGFloat value, velocity, target, k, d;
} SRSpring;
static void SpringSetResponse(SRSpring *s, CGFloat response, CGFloat dampingFraction) {
  s->k = pow(2 * M_PI / response, 2);
  s->d = 4 * M_PI * dampingFraction / response;
}
static BOOL SpringStep(SRSpring *s, CGFloat dt) {   // returns YES while moving
  for (int i = 0; i < 8; i++) {
    CGFloat h = dt / 8, acc = -s->k * (s->value - s->target) - s->d * s->velocity;
    s->velocity += acc * h;
    s->value += s->velocity * h;
  }
  if (fabs(s->value - s->target) < 1e-4 && fabs(s->velocity) < 1e-3) {
    s->value = s->target;
    s->velocity = 0;
    return NO;
  }
  return YES;
}

// ---------------------------------------------------------------- traffic lights
// Standard window buttons only show their ×/–/+ glyphs while the pointer is over the button group. On current macOS
// they ask the window's theme frame (NSThemeFrame -_mouseInGroup:, set by -mouseEnteredLeftButtonGroup /
// -mouseExitedLeftButtonGroup), then refresh on -mouseEnteredOrExited; older systems asked the buttons' superview.
@interface SRTrafficLights : NSView
@property (nonatomic) BOOL mouseInside;
@end
@implementation SRTrafficLights
- (instancetype)initWithStyleMask:(NSWindowStyleMask)style {
  if (!(self = [super initWithFrame:NSZeroRect])) {
    return nil;
  }
  CGFloat x = 0, h = 0;
  for (NSNumber *t in @[ @(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton) ]) {
    NSButton *b = [NSWindow standardWindowButton:(NSWindowButton)t.integerValue forStyleMask:style];
    [b setFrameOrigin:NSMakePoint(x, 0)];
    [self addSubview:b];
    x += NSWidth(b.frame) + kLightsSpacing;
    h = MAX(h, NSHeight(b.frame));
  }
  [self setFrameSize:NSMakeSize(x - kLightsSpacing, h)];
  return self;
}
- (BOOL)_mouseInGroup:(NSButton *)button {
  return self.mouseInside;
}
- (void)setMouseInside:(BOOL)inside {
  if (_mouseInside == inside) {
    return;
  }
  _mouseInside = inside;
  NSView *themeFrame = self.window.contentView.superview;
  SEL sel = NSSelectorFromString(inside ? @"mouseEnteredLeftButtonGroup" : @"mouseExitedLeftButtonGroup");
  if ([themeFrame respondsToSelector:sel]) {
    ((void (*)(id, SEL))[themeFrame methodForSelector:sel])(themeFrame, sel);
  }
  SEL refresh = NSSelectorFromString(@"mouseEnteredOrExited");
  for (NSView *b in self.subviews) {
    if ([b respondsToSelector:refresh]) {
      ((void (*)(id, SEL))[b methodForSelector:refresh])(b, refresh);
    }
    b.needsDisplay = YES;
  }
}
@end

// Title strip and margins: dragging them moves the window.
@interface SRDragView : NSView @end
@implementation SRDragView
- (void)mouseDown:(NSEvent *)e {
  [self.window performWindowDragWithEvent:e];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
  return YES;
}
@end

static BOOL MoreContrast(void) {
  return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast;
}
static NSTextField *Label(NSFont *font, NSColor *color) {
  NSTextField *l = [NSTextField labelWithString:@""];
  l.font = font;
  l.textColor = color;
  l.lineBreakMode = NSLineBreakByTruncatingMiddle;   // the profile is at the end
  return l;
}

// Whether the person looks or is in control, and the button that changes it.
@interface SRControlBar : SRDragView
@property (nonatomic) SRControl control;
@end
@implementation SRControlBar {
  NSImageView *_symbol;
  NSTextField *_label;
  NSButton *_button;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.wantsLayer = YES;
    self.layer.cornerRadius = 8;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    _symbol = [NSImageView new];
    _symbol.cell.accessibilityElement = NO;
    _label = Label([NSFont systemFontOfSize:12], NSColor.labelColor);
    _button = [NSButton buttonWithTitle:@"" target:nil action:nil];
    _button.controlSize = NSControlSizeSmall;
    _button.font = [NSFont systemFontOfSize:11];
    for (NSView *v in @[ _symbol, _label, _button ]) {
      [self addSubview:v];
    }
  }
  return self;
}
- (void)setControl:(SRControl)control {
  _control = control;
  BOOL taken = control == SRControlTaken;
  self.hidden = control == SRControlPlain;
  _symbol.image = [NSImage imageWithSystemSymbolName:taken ? @"hand.raised.fill" : @"eye" accessibilityDescription:nil];
  _button.title = taken ? @"Give Back" : @"Take Over";
  _button.action = taken ? @selector(giveBack:) : @selector(takeOver:);
  _button.target = self.window.delegate;
  _button.bezelColor = taken ? nil : NSColor.controlAccentColor;
  self.needsLayout = self.needsDisplay = YES;
}
- (void)layout {
  [super layout];
  CGFloat h = NSHeight(self.bounds), w = NSWidth(self.bounds);
  [_button sizeToFit];
  NSSize b = _button.frame.size;
  [_button setFrameOrigin:NSMakePoint(w - b.width - 5, round((h - b.height) / 2))];
  _symbol.frame = NSMakeRect(8, (h - 16) / 2, 16, 16);
  BOOL taken = _control == SRControlTaken;
  CGFloat room = NSMinX(_button.frame) - 30 - 4;
  _label.stringValue = taken ? @"You’re in control, an agent can still use it" : @"Looking, an agent is using this";
  if (_label.intrinsicContentSize.width > room) {
    _label.stringValue = taken ? @"In control" : @"Looking";
  }
  _label.frame = NSMakeRect(30, round((h - 15) / 2), MAX(room, 0), 15);
}
- (BOOL)wantsUpdateLayer {
  return YES;
}
- (void)updateLayer {
  NSColor *tint = _control == SRControlTaken ? NSColor.systemGreenColor : NSColor.systemBlueColor;
  self.layer.backgroundColor = [tint colorWithAlphaComponent:0.22].CGColor;
  self.layer.borderColor = NSColor.labelColor.CGColor;
  self.layer.borderWidth = MoreContrast() ? 1 : 0;
}
@end

// Phone screen hairline, shown with the chrome.
@interface SRHairline : NSView @property CGFloat radius;
@end
@implementation SRHairline
- (void)drawRect:(NSRect)r {
  CGPathRef p = CreateContinuousRect(NSInsetRect(self.bounds, 0.5, 0.5), _radius, _radius, _radius, _radius, NSHeight(self.bounds));
  CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
  CGContextAddPath(ctx, p);
  CGContextSetStrokeColorWithColor(ctx, (MoreContrast() ? NSColor.labelColor : NSColor.quaternaryLabelColor).CGColor);
  CGContextSetLineWidth(ctx, 1);
  CGContextStrokePath(ctx);
  CGPathRelease(p);
}
- (NSView *)hitTest:(NSPoint)p {
  return nil;
}
@end

// ---------------------------------------------------------------- root view: hover tracking
typedef NS_ENUM(NSInteger, SRHover) { SRHoverNone, SRHoverTitleBar, SRHoverStatusBar, SRHoverContent, SRHoverChrome };
typedef NS_ENUM(NSInteger, SRResizeAxis) { SRResizeAxisNone, SRResizeAxisWidth, SRResizeAxisHeight, SRResizeAxisBoth };

@interface SRMirrorWindow ()
- (void)hoverAt:(NSPoint)p;
- (void)hoverExited;
- (void)layoutViews;
- (void)setChromeVisible:(BOOL)visible;
- (void)applyState;
- (void)resetWindowShape;
- (void)resetResizeAxis;
@end

@interface SRMirrorRootView : SRDragView
@property (weak) SRMirrorWindow *mirror;
@end
@implementation SRMirrorRootView
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea *a in self.trackingAreas) {
    [self removeTrackingArea:a];
  }
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
      options:NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e {
  [self.mirror hoverAt:[self convertPoint:e.locationInWindow fromView:nil]];
}
- (void)mouseMoved:(NSEvent *)e {
  [self.mirror hoverAt:[self convertPoint:e.locationInWindow fromView:nil]];
}
- (void)mouseExited:(NSEvent *)e {
  [self.mirror hoverExited];
}
- (void)resizeSubviewsWithOldSize:(NSSize)old {   // window resized: scale the screen
  [super resizeSubviewsWithOldSize:old];
  [self.mirror layoutViews];
  [self.mirror applyState];
}
- (void)viewWillStartLiveResize {
  [super viewWillStartLiveResize];
  [self.mirror resetResizeAxis];
}
- (void)viewDidEndLiveResize {
  [super viewDidEndLiveResize];
  [self.mirror resetWindowShape];
}
- (NSView *)hitTest:(NSPoint)p {
  NSView *v = [super hitTest:p];
  return [v isKindOfClass:NSVisualEffectView.class] ? self : v;   // the material is a drag surface
}
@end

// ---------------------------------------------------------------- window
@implementation SRMirrorWindow {
  SRMirrorRootView *_root;
  NSVisualEffectView *_material;
  SRHairline *_hairline;
  SRDragView *_strip;
  SRTrafficLights *_lights;
  NSTextField *_name, *_place;
  NSArray<NSButton *> *_buttons;   // left to right; the last is More, with all that the others do
  SRControlBar *_bar;
  NSView *_screen;
  NSSize _size;            // device screen size (points)
  CGFloat _radius;         // device screen corner radius c, at 1:1 (scales with the screen)
  SRSpring _shape, _stripAlpha;
  SRHover _hover;
  SRResizeAxis _resizeAxis;   // what drives the size during this live resize
  CADisplayLink *_link;
  CFTimeInterval _lastTick;
  NSString *_placeText;
  NSUInteger _said;
}

- (instancetype)initWithScreenView:(NSView *)screenView size:(NSSize)size cornerRadius:(CGFloat)cornerRadius {
  NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                            NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;
  NSRect frame = NSMakeRect(0, 0, size.width + 2 * kMargin, size.height + kStrip + kMargin);
  if (!(self = [super initWithContentRect:frame styleMask:style backing:NSBackingStoreBuffered defer:NO])) {
    return nil;
  }
  _size = size;
  _radius = cornerRadius;
  self.titlebarAppearsTransparent = YES;
  self.titleVisibility = NSWindowTitleHidden;
  self.opaque = NO;
  self.backgroundColor = NSColor.clearColor;
  self.hasShadow = YES;
  self.releasedWhenClosed = NO;
  self.collectionBehavior |= NSWindowCollectionBehaviorFullScreenNone;   // the zoom button zooms (to fit the screen)
  // SkyRoom draws its own title strip; the system one would sit over it (and over the screen while hidden). A sheet dims the window
  // but for the places of the system's buttons that aren't hidden themselves
  [self standardWindowButton:NSWindowCloseButton].superview.superview.hidden = YES;
  for (NSNumber *t in @[ @(NSWindowCloseButton), @(NSWindowMiniaturizeButton), @(NSWindowZoomButton) ]) {
    [self standardWindowButton:(NSWindowButton)t.integerValue].hidden = YES;
  }

  _root = [[SRMirrorRootView alloc] initWithFrame:frame];
  _root.mirror = self;
  _place = Label([NSFont systemFontOfSize:11], NSColor.secondaryLabelColor);
  _name = Label([NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSColor.labelColor);
  _bar = [[SRControlBar alloc] initWithFrame:NSZeroRect];
  _bar.hidden = YES;
  _root.wantsLayer = YES;
  _material = [[NSVisualEffectView alloc] initWithFrame:frame];   // the chrome background (SwiftUI .ultraThinMaterial)
  _material.material = NSVisualEffectMaterialUnderWindowBackground;
  _material.blendingMode = NSVisualEffectBlendingModeBehindWindow;
  _material.state = NSVisualEffectStateActive;
  _material.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  _screen = screenView;
  _screen.wantsLayer = YES;
  _screen.layer.cornerRadius = _radius;
  _screen.layer.cornerCurve = kCACornerCurveContinuous;
  _screen.layer.masksToBounds = YES;
  _hairline = [[SRHairline alloc] initWithFrame:NSZeroRect];
  _hairline.radius = _radius;
  _strip = [[SRDragView alloc] initWithFrame:NSZeroRect];
  _lights = [[SRTrafficLights alloc] initWithStyleMask:style];
  _buttons = @[ [self button:@"slider.horizontal.3" label:@"Conditions" action:@selector(conditions:)],
                [self button:@"camera" label:@"Screenshot" action:@selector(screenshot:)], [self button:@"sidebar.right" label:@"Inspector" action:@selector(inspector:)],
                [self button:@"viewfinder" label:@"Mark for Agent" action:@selector(mark:)],
                [self button:@"ellipsis" label:@"More" action:@selector(showMenu:)] ];
  _buttons[1].toolTip = @"Copy a screenshot. With Option, save it as a file";
  for (NSView *v in [@[ _lights, _name, _place ] arrayByAddingObjectsFromArray:_buttons]) {
    [_strip addSubview:v];
  }
  for (NSView *v in @[ _material, _screen, _hairline, _bar, _strip ]) {
    [_root addSubview:v];
  }
  self.contentView = _root;

  _shape.value = _shape.target = _stripAlpha.value = _stripAlpha.target = 1;
  SpringSetResponse(&_shape, 0.28, 1);
  SpringSetResponse(&_stripAlpha, 0.7, 1);
  [self layoutViews];
  [self applyState];
  [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(displayOptionsChanged:)
                                                         name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
  // SKYROOM_CHROME_DEMO=<seconds> (testing): reveal/hide a hidden frame on a timer, without a mouse
  double demo = getenv("SKYROOM_CHROME_DEMO") ? atof(getenv("SKYROOM_CHROME_DEMO")) : 0;
  if (demo > 0) {
    __weak SRMirrorWindow *weakSelf = self;
    [NSTimer scheduledTimerWithTimeInterval:demo repeats:YES block:^(NSTimer *t) {
      SRMirrorWindow *w = weakSelf;
      if (!w) {
        [t invalidate];
        return;
      }
      [w setChromeVisible:!w.isExpanded];
    }];
  }
  return self;
}

- (void)dealloc {
  [_link invalidate];
}
- (BOOL)canBecomeKeyWindow {
  return YES;
}
- (BOOL)canBecomeMainWindow {
  return YES;
}
- (void)becomeKeyWindow {
  [super becomeKeyWindow];
  _name.textColor = NSColor.labelColor;
}
- (void)resignKeyWindow {
  [super resignKeyWindow];
  _name.textColor = NSColor.secondaryLabelColor;
}
- (void)displayOptionsChanged:(NSNotification *)n {
  _hairline.needsDisplay = _bar.needsDisplay = YES;
}

// ---------------------------------------------------------------- what the frame says and does
- (NSButton *)button:(NSString *)symbol label:(NSString *)label action:(SEL)action {
  NSButton *b = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label] target:self action:action];
  b.toolTip = label;
  b.accessibilityLabel = label;
  if (@available(macOS 26.0, *)) {
    b.bezelStyle = NSBezelStyleGlass;
    b.borderShape = NSControlBorderShapeCircle;
  } else {
    b.bezelStyle = NSBezelStyleCircular;
  }
  return b;
}
- (id<SRFrameDelegate>)frameDelegate {
  return (id<SRFrameDelegate>)self.delegate;
}
- (void)conditions:(id)sender {
  [self.frameDelegate conditions:sender];
}
- (void)inspector:(id)sender {
  [self.frameDelegate inspector:sender];
}
- (void)screenshot:(id)sender {
  [self.frameDelegate screenshot:sender];
}
- (void)mark:(id)sender {
  [self.frameDelegate mark:sender];
}
- (void)showMenu:(NSButton *)sender {
  [[self.frameDelegate frameMenu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds) + 4) inView:sender];
}
- (void)setName:(NSString *)name place:(NSString *)place {
  self.title = place.length ? [NSString stringWithFormat:@"%@, %@", name, place] : name;
  _name.stringValue = name;
  _placeText = [place copy];
  _place.stringValue = _place.toolTip = place ?: @"";
  [self layoutViews];
}
- (void)say:(NSString *)text {
  _place.stringValue = text;
  NSUInteger said = ++_said;
  SRAnnounce(self, text);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    if (self->_said == said) {
      self->_place.stringValue = self->_placeText ?: @"";
    }
  });
}
- (void)setControl:(SRControl)control {
  if (control == _control) {
    return;
  }
  CGFloat before = self.top;
  _control = control;
  _bar.control = control;
  if (self.top != before) {   // the screen stays where it is
    NSRect frame = self.frame;
    frame.size.height += self.top - before;
    [self setFrame:frame display:YES];
  }
  [self layoutViews];
  [self applyState];
}
- (void)setInspected:(BOOL)inspected {
  _inspected = inspected;
  _buttons[2].bezelColor = inspected ? NSColor.controlAccentColor : nil;
  _buttons[2].contentTintColor = inspected ? NSColor.whiteColor : nil;
  _buttons[2].accessibilityValue = inspected ? @"shown" : @"hidden";
}
- (void)setFrameHidden:(BOOL)hidden {
  _frameHidden = hidden;
  [self setChromeVisible:NO];
}

// ---------------------------------------------------------------- geometry
// The frame is always the scaled screen plus the chrome around it.
- (CGFloat)top {
  return kStrip + (_control == SRControlPlain ? 0 : kBarRoom);
}
- (NSSize)frameSizeFor:(CGFloat)scale {
  return NSMakeSize(_size.width * scale + 2 * kMargin, _size.height * scale + self.top + kMargin);
}
- (CGFloat)scale {
  return (NSWidth(self.frame) - 2 * kMargin) / _size.width;
}
- (void)setScale:(CGFloat)scale {
  [self resizeTo:[self frameSizeFor:MAX(scale, kMinScreenWidth / _size.width)]];
}
- (void)resizeTo:(NSSize)size {   // keeps the screen's top-left
  [self setFrame:NSMakeRect(NSMinX(self.frame), NSMaxY(self.frame) - size.height, size.width, size.height) display:YES];
  [self layoutViews];
  [self applyState];
}
- (NSRect)screenFrame {
  return NSMakeRect(NSMinX(self.frame) + kMargin, NSMinY(self.frame) + kMargin,
                    NSWidth(self.frame) - 2 * kMargin, NSHeight(self.frame) - self.top - kMargin);
}
- (BOOL)isExpanded {
  return _shape.target > 0.5;
}
- (NSSize)screenSize {
  return _size;
}
- (void)setScreenSize:(NSSize)size {   // keeps the current scale
  if (NSEqualSizes(size, _size)) {
    return;
  }
  CGFloat scale = self.scale;
  _size = size;
  [self resizeTo:[self frameSizeFor:scale]];
}
- (void)setScreenTopLeft:(NSPoint)topLeft {
  [self setFrameTopLeftPoint:NSMakePoint(topLeft.x - kMargin, topLeft.y + self.top)];
}

- (CGFloat)maxScaleIn:(NSRect)area {
  return MIN((NSWidth(area) - 2 * kMargin) / _size.width, (NSHeight(area) - self.top - kMargin) / _size.height);
}
- (void)resetResizeAxis {
  _resizeAxis = SRResizeAxisNone;
}
- (NSSize)constrainFrameSize:(NSSize)proposed {
  // A side edge proposes the current size on the other axis: follow the axis it moves. A corner proposes both from
  // the pointer; follow the point on the aspect-ratio line nearest the pointer. Decided once per live resize —
  // re-deciding per event flips between axes on a diagonal drag (the constrained size never matches the pointer).
  NSSize cur = self.frame.size;
  SRResizeAxis axis = _resizeAxis;
  if (axis == SRResizeAxisNone) {
    BOOL w = proposed.width != cur.width, h = proposed.height != cur.height;
    axis = w && h ? SRResizeAxisBoth : h ? SRResizeAxisHeight : SRResizeAxisWidth;
    if (self.inLiveResize && (w || h)) {
      _resizeAxis = axis;
    }
  }
  CGFloat W = _size.width, H = _size.height, pw = proposed.width - 2 * kMargin, ph = proposed.height - self.top - kMargin;
  CGFloat s = axis == SRResizeAxisWidth ? pw / W : axis == SRResizeAxisHeight ? ph / H : (W * pw + H * ph) / (W * W + H * H);
  NSScreen *screen = self.screen ?: NSScreen.mainScreen;
  CGFloat lo = kMinScreenWidth / _size.width, hi = MAX(lo, [self maxScaleIn:screen.visibleFrame]);
  return [self frameSizeFor:MAX(lo, MIN(hi, s))];
}
- (NSRect)standardFrameIn:(NSRect)area {
  NSSize fs = [self frameSizeFor:MAX(kMinScreenWidth / _size.width, [self maxScaleIn:area])];
  // stay where the window is, as far as the area allows
  CGFloat x = MAX(NSMinX(area), MIN(NSMinX(self.frame), NSMaxX(area) - fs.width));
  CGFloat top = MIN(NSMaxY(area), MAX(NSMaxY(self.frame), NSMinY(area) + fs.height));
  return NSMakeRect(x, top - fs.height, fs.width, fs.height);
}

- (void)layoutViews {
  NSRect b = _root.bounds;
  CGFloat radius = self.screenRadius;
  _screen.frame = NSMakeRect(kMargin, kMargin, NSWidth(b) - 2 * kMargin, NSHeight(b) - self.top - kMargin);
  _screen.layer.cornerRadius = radius;
  _hairline.frame = _screen.frame;
  if (_hairline.radius != radius) {
    _hairline.radius = radius;
    _hairline.needsDisplay = YES;
  }
  NSSize ls = _lights.frame.size;
  [_lights setFrameOrigin:NSMakePoint(kLightsInset, (kStrip - ls.height) / 2)];
  [_strip setFrameSize:NSMakeSize(NSWidth(b), kStrip)];
  _bar.frame = NSMakeRect(kMargin, NSHeight(b) - kStrip - kBar, NSWidth(b) - 2 * kMargin, kBar);

  CGFloat left = NSMaxX(_lights.frame) + 12, right = NSWidth(b) - kMargin;
  BOOL all = right - _buttons.count * (kButton + kButtonGap) - left >= kTitleRoom;
  for (NSButton *button in _buttons.reverseObjectEnumerator) {
    button.hidden = !all && button != _buttons.lastObject;
    if (!button.hidden) {
      button.frame = NSMakeRect(right - kButton, (kStrip - kButton) / 2, kButton, kButton);
      right -= kButton + kButtonGap;
    }
  }
  BOOL alone = !_placeText.length;
  _name.frame = NSMakeRect(left, alone ? 12 : 19, MAX(right - left, 0), 16);
  _place.frame = NSMakeRect(left, 5, MAX(right - left, 0), 14);
}

- (CGFloat)screenRadius {
  return _radius * (NSWidth(_root.bounds) - 2 * kMargin) / _size.width;
}

static CGFloat Lerp(CGFloat a, CGFloat b, CGFloat t) {
  return a + (b - a) * t;
}

// Shape, strip and hairline for the current spring values.
- (void)applyState {
  CGFloat p = _shape.value, alpha = MAX(0, MIN(1, _stripAlpha.value));
  NSRect b = _root.bounds;
  // insets (top, sides, bottom) and radii interpolate between "just the screen" and "the whole frame"
  CGFloat top = Lerp(kStrip, 0, p), side = _control == SRControlPlain ? Lerp(kMargin, 0, p) : 0;
  CGFloat r = self.screenRadius, rTop = _control == SRControlPlain ? Lerp(r, kTopRadius, p) : kTopRadius, rBottom = r + kMargin - side;
  CGRect shape = CGRectMake(side, top, NSWidth(b) - 2 * side, NSHeight(b) - top - side);   // top-left origin
  CGPathRef path = CreateContinuousRect(shape, rTop, rTop, rBottom, rBottom, NSHeight(b));
  if ([self respondsToSelector:@selector(_setCornerPath:)]) {
    [self _setCornerPath:path];
  }
  CGPathRelease(path);
  // the strip slides down by its height while hidden (it then sits, invisible, over the top of the screen)
  [_strip setFrameOrigin:NSMakePoint(0, NSHeight(b) - kStrip - kStrip * (1 - p))];
  _strip.alphaValue = alpha;
  _strip.hidden = alpha < 0.01 && p < 0.01;
  _hairline.alphaValue = p;
}

// ---------------------------------------------------------------- animation
- (void)setChromeVisible:(BOOL)visible {
  visible |= !_frameHidden;
  CGFloat target = visible ? 1 : 0;
  if (_shape.target == target) {
    return;
  }
  _shape.target = target;
  _stripAlpha.target = target;
  if (!self.visible || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    _shape.value = _stripAlpha.value = target;
    [self applyState];
    [self resetWindowShape];
    return;
  }
  SpringSetResponse(&_stripAlpha, visible ? 0.7 : 0.14, 1);
  if (!_link) {
    _link = [_root displayLinkWithTarget:self selector:@selector(tick:)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    _lastTick = CACurrentMediaTime();
  }
}
- (void)tick:(CADisplayLink *)link {
  CFTimeInterval now = CACurrentMediaTime();
  CGFloat dt = MIN(0.05, MAX(0.001, now - _lastTick));
  _lastTick = now;
  BOOL a = SpringStep(&_shape, dt), b = SpringStep(&_stripAlpha, dt);
  [self applyState];
  if (!a && !b) {
    [_link invalidate];
    _link = nil;
    [self resetWindowShape];
  }
}
- (void)resetWindowShape {
  if ([self respondsToSelector:@selector(_setNeedsToResetDragMargins:)]) {
    [self _setNeedsToResetDragMargins:YES];
  }
  [self invalidateShadow];
}

// ---------------------------------------------------------------- hover
- (SRHover)hoverForPoint:(NSPoint)p {
  NSRect r = _screen.frame;
  if (!NSPointInRect(p, _root.bounds)) {
    return SRHoverNone;
  }
  if (p.y >= NSMaxY(r)) {
    return SRHoverTitleBar;
  }
  if (NSPointInRect(p, r)) {
    return p.y >= NSMaxY(r) - kStatusBarZone ? SRHoverStatusBar : SRHoverContent;
  }
  return SRHoverChrome;
}
- (void)hoverAt:(NSPoint)p {
  _lights.mouseInside = !_strip.hidden && NSPointInRect([_strip convertPoint:p fromView:_root], NSInsetRect(_lights.frame, -2, -2));
  if (NSEvent.pressedMouseButtons) {
    return;   // a drag on the screen is a touch, not hover
  }
  SRHover h = [self hoverForPoint:p], prev = _hover;
  _hover = h;
  switch (h) {
    case SRHoverTitleBar:
      case SRHoverStatusBar:
        [self setChromeVisible:YES];
        break;
    case SRHoverContent:
      case SRHoverNone:
        [self setChromeVisible:NO];
        break;
    case SRHoverChrome:   // the margins keep the chrome only if the pointer came from it or from the top
      if (prev != SRHoverTitleBar && prev != SRHoverStatusBar && prev != SRHoverChrome) {
        [self setChromeVisible:NO];
      }
      break;
  }
}
- (void)hoverExited {
  _lights.mouseInside = NO;
  _hover = SRHoverNone;
  if (!NSEvent.pressedMouseButtons) {
    [self setChromeVisible:NO];
  }
}
@end
