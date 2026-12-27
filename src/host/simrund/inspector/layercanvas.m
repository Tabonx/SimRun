// layercanvas.m — see layercanvas.h.
#import "layercanvas.h"
#import "layermirror.h"
#import "layerscene.h"

static const CGFloat kTurn = M_PI / 540;   // for each point, Xcode's
static const CGFloat kLine = 10;           // points that a mouse wheel's line scrolls

@implementation SRLayerCanvas {
  CALayer *_outline, *_hover;   // over the app's screen
  NSPoint _down, _clicked;
  BOOL _dragged;
}
static CALayer *Outline(CGFloat width, CGFloat fill) {
  CALayer *outline = [CALayer layer];
  outline.borderColor = NSColor.systemBlueColor.CGColor;
  outline.backgroundColor = [NSColor.systemBlueColor colorWithAlphaComponent:fill].CGColor;
  outline.borderWidth = width;
  outline.hidden = YES;
  return outline;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.layer = [CALayer layer];   // layer-hosting: set before wantsLayer
  self.wantsLayer = YES;
  self.layer.masksToBounds = YES;
  _outline = Outline(2, 0.15);
  _hover = Outline(1, 0);
  self.layer.sublayers = @[ _hover, _outline ];
  self.accessibilityElement = NO;
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                                                       owner:self userInfo:nil]];
  return self;
}
- (BOOL)takesInput {
  return _picks || _scene;
}
- (NSView *)hitTest:(NSPoint)p {
  return self.takesInput ? [super hitTest:p] : nil;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
  return YES;
}
- (void)resetCursorRects {
  if (self.takesInput) {
    [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor];
  }
}
- (void)setFrameSize:(NSSize)size {
  [super setFrameSize:size];
  [self refit];
}

// ---------------------------------------------------------------- what it shows
- (void)setMirror:(SRLayerMirror *)mirror {
  _mirror = mirror;
  [self refit];
}
- (void)setPicks:(BOOL)picks {
  _picks = picks;
  [self hover:nil];
  [self.window invalidateCursorRectsForView:self];
}
- (void)setScene:(SRLayerScene *)scene {
  [self hover:nil];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  [_scene.cameraLayer removeFromSuperlayer];
  _scene = scene;
  if (scene) {
    [self.layer addSublayer:scene.cameraLayer];
  }
  self.layer.backgroundColor = scene ? [NSColor colorWithWhite:0.93 alpha:1].CGColor : nil;
  [CATransaction commit];
  [self.window invalidateCursorRectsForView:self];
  [self refit];
}
- (void)setSelected:(NSNumber *)selected {
  _selected = selected;
  _scene.selectedNode = selected;
  [self refit];
}
- (CGFloat)scale {
  CGFloat width = _mirror.rootLayer.bounds.size.width;
  return width ? NSWidth(self.bounds) / width : 1;
}
- (void)place:(CALayer *)outline around:(NSNumber *)nid {
  CGRect r = nid && !_scene ? [_mirror screenRectOfNode:nid] : CGRectNull;
  CGFloat s = self.scale;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  outline.hidden = CGRectIsNull(r);
  if (!outline.hidden) {
    outline.frame = CGRectMake(r.origin.x * s, NSHeight(self.bounds) - CGRectGetMaxY(r) * s, r.size.width * s, r.size.height * s);
  }
  [CATransaction commit];
}
- (void)refit {
  [_scene layoutInSize:self.bounds.size];
  [self place:_outline around:_selected];
}

// ---------------------------------------------------------------- the pointer
- (NSPoint)pointOf:(NSEvent *)e {   // a layer-hosting view's coordinates are its layer's
  return [self convertPoint:e.locationInWindow fromView:nil];
}
- (CGPoint)screenPointAt:(NSPoint)p {
  CGFloat s = self.scale;
  return CGPointMake(p.x / s, (NSHeight(self.bounds) - p.y) / s);
}
- (NSArray<NSNumber *> *)nodesAt:(NSPoint)p {
  return _scene ? [_scene nodesAtPoint:p] : [_mirror nodesAtPoint:[self screenPointAt:p]];
}
// What a click there selects: a further one at the same place, the next one below.
- (NSNumber *)nodeAt:(NSPoint)p {
  NSArray<NSNumber *> *nodes = [self nodesAt:p];
  NSUInteger at = _selected && hypot(p.x - _clicked.x, p.y - _clicked.y) < 3 ? [nodes indexOfObject:_selected] : NSNotFound;
  return at == NSNotFound ? nodes.firstObject : nodes[(at + 1) % nodes.count];
}
- (void)hover:(NSNumber *)nid {
  _scene.hoveredNode = nid;
  [self place:_hover around:nid];
}
- (void)mouseMoved:(NSEvent *)e {
  [self hover:self.takesInput ? [self nodeAt:[self pointOf:e]] : nil];
}
- (void)mouseExited:(NSEvent *)e {
  [self hover:nil];
}
- (void)mouseDown:(NSEvent *)e {
  _down = e.locationInWindow;
  _dragged = NO;
}
- (void)mouseDragged:(NSEvent *)e {
  _dragged = _dragged || hypot(e.locationInWindow.x - _down.x, e.locationInWindow.y - _down.y) >= 3;
  if (!_dragged || !_scene) {
    return;
  }
  BOOL straight = !_scene.yaw && !_scene.pitch;
  [self hover:nil];
  _scene.yaw += e.deltaX * kTurn;
  if (!(e.modifierFlags & NSEventModifierFlagShift)) {
    _scene.pitch += e.deltaY * kTurn;
  }
  if (straight) {
    self.onTurn();
  }
}
- (void)mouseUp:(NSEvent *)e {
  if (_dragged) {
    return;
  }
  NSPoint p = [self pointOf:e];
  NSNumber *nid = [self nodeAt:p];
  if (_scene && !nid && e.clickCount == 2) {
    [self turn:_scene.yaw || _scene.pitch];
    return;
  }
  _clicked = p;
  self.onSelect(nid, nid && _scene ? [_scene screenPointAt:p ofNode:nid] : [self screenPointAt:p]);
}
- (void)zoomBy:(CGFloat)factor with:(NSEvent *)e {
  if (!_scene) {
    self.onZoom();
  }
  [self hover:nil];
  [_scene zoomTo:_scene.zoom * factor at:[self pointOf:e]];
}
- (void)scrollWheel:(NSEvent *)e {
  CGFloat unit = e.hasPreciseScrollingDeltas ? 1 : kLine;
  if (e.modifierFlags & NSEventModifierFlagOption && self.takesInput) {
    [self zoomBy:exp(e.scrollingDeltaY * unit * 0.01) with:e];
  } else if (_scene) {
    [self hover:nil];
    _scene.pan = CGPointMake(_scene.pan.x + e.scrollingDeltaX * unit, _scene.pan.y - e.scrollingDeltaY * unit);
  } else {
    [super scrollWheel:e];
  }
}
- (void)magnifyWithEvent:(NSEvent *)e {
  if (self.takesInput) {
    [self zoomBy:1 + e.magnification with:e];
  } else {
    [super magnifyWithEvent:e];
  }
}

// ---------------------------------------------------------------- the buttons
- (void)animate:(dispatch_block_t)change {
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    change();
  } else {
    [_scene animate:change];
  }
}
- (void)turn:(BOOL)turned {
  [self animate:^{
    [self->_scene turn:turned];
  }];
}
- (void)fit {
  [self animate:^{
    [self->_scene fit];
  }];
}
- (void)zoomTo:(CGFloat)zoom {
  [self animate:^{
    [self->_scene zoomTo:zoom at:CGPointMake(NSMidX(self.bounds), NSMidY(self.bounds))];
  }];
}
static const CGFloat kSteps[] = { 0.1, 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 12, 16 };
static const int kStepCount = sizeof kSteps / sizeof *kSteps;
- (void)zoomIn {
  int i = 0;
  while (i < kStepCount - 1 && kSteps[i] < _scene.zoom * 1.01) {
    i++;
  }
  [self zoomTo:kSteps[i]];
}
- (void)zoomOut {
  int i = kStepCount - 1;
  while (i > 0 && kSteps[i] > _scene.zoom * 0.99) {
    i--;
  }
  [self zoomTo:kSteps[i]];
}
- (void)actualSize {
  [self zoomTo:1];
}
@end
