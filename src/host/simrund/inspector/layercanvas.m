// layercanvas.m — see layercanvas.h.
#import "layercanvas.h"
#import "layermirror.h"
#import "layerscene.h"

@implementation SRLayerCanvas {
  CALayer *_fit;       // the copy's parent, as large as the screen; in the window only to show it
  CALayer *_outline;
  NSPoint _down;
  BOOL _dragged;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  self.layer = [CALayer layer];   // layer-hosting: set before wantsLayer
  self.wantsLayer = YES;
  self.layer.masksToBounds = YES;
  _fit = [CALayer layer];
  _outline = [CALayer layer];
  _outline.borderColor = NSColor.systemBlueColor.CGColor;
  _outline.backgroundColor = [NSColor.systemBlueColor colorWithAlphaComponent:0.15].CGColor;
  _outline.borderWidth = 2;
  _outline.zPosition = 1;
  [self.layer addSublayer:_outline];
  self.accessibilityElement = NO;
  return self;
}
- (BOOL)takesInput {
  return _picks || _showsCopy || _scene;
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
  if (mirror != _mirror) {
    [_mirror.rootLayer removeFromSuperlayer];
    _mirror = mirror;
    if (mirror) {
      [_fit addSublayer:mirror.rootLayer];
    }
  }
  [self refit];
}
- (void)setPicks:(BOOL)picks {
  _picks = picks;
  [self.window invalidateCursorRectsForView:self];
}
- (void)setShowsCopy:(BOOL)shows {
  _showsCopy = shows;
  [self show];
}
- (void)setScene:(SRLayerScene *)scene {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  [_scene.cameraLayer removeFromSuperlayer];
  _scene = scene;
  if (scene) {
    [self.layer addSublayer:scene.cameraLayer];
  }
  [CATransaction commit];
  [self show];
}
- (void)show {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  self.layer.backgroundColor = _scene ? [NSColor colorWithWhite:0.93 alpha:1].CGColor : _showsCopy ? NSColor.blackColor.CGColor : nil;
  if (_showsCopy && !_scene) {
    [self.layer insertSublayer:_fit atIndex:0];
  } else {
    [_fit removeFromSuperlayer];
  }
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
- (void)refit {
  NSSize size = self.bounds.size;
  CGFloat s = self.scale;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _fit.bounds = (CGRect){ CGPointZero, _mirror.rootLayer.bounds.size };
  _fit.position = CGPointMake(size.width / 2, size.height / 2);
  _fit.transform = CATransform3DMakeScale(s, s, 1);
  self.layer.sublayerTransform = SRScenePerspective(size);
  [_scene layoutInSize:size];
  CGRect r = _selected && !_scene ? [_mirror screenRectOfNode:_selected] : CGRectNull;
  _outline.hidden = CGRectIsNull(r);
  if (!_outline.hidden) {
    r = [_fit convertRect:r fromLayer:_mirror.rootLayer];
    _outline.frame = CGRectMake(r.origin.x * s, r.origin.y * s, r.size.width * s, r.size.height * s);
  }
  [CATransaction commit];
}

// ---------------------------------------------------------------- the mouse
- (void)mouseDown:(NSEvent *)e {
  _down = e.locationInWindow;
  _dragged = NO;
}
- (void)mouseDragged:(NSEvent *)e {
  _dragged = _dragged || hypot(e.locationInWindow.x - _down.x, e.locationInWindow.y - _down.y) >= 3;
  if (_dragged) {
    _scene.yaw += e.deltaX * 0.01;
    _scene.pitch += e.deltaY * 0.01;
  }
}
- (void)mouseUp:(NSEvent *)e {
  if (_dragged) {
    return;
  }
  if (_scene && e.clickCount == 2) {
    [self turnScene];
    return;
  }
  CGPoint p = NSPointToCGPoint([self convertPoint:e.locationInWindow fromView:nil]);   // a layer-hosting view's coordinates are its layer's
  CGFloat s = self.scale;
  NSNumber *nid = _scene ? [_scene nodeAtPoint:p fromLayer:self.layer] : [_mirror nodeAtPoint:CGPointMake(p.x / s, p.y / s) fromLayer:_fit];
  self.onSelect([nid isEqual:@1] ? nil : nid);
}
- (void)scrollWheel:(NSEvent *)e {
  if (_scene) {
    _scene.pan = CGPointMake(_scene.pan.x + e.scrollingDeltaX, _scene.pan.y - e.scrollingDeltaY);
  } else if (!_showsCopy) {
    [super scrollWheel:e];
  }
}
- (void)magnifyWithEvent:(NSEvent *)e {
  if (_scene) {
    _scene.zoom *= 1 + e.magnification;
  } else if (!_showsCopy) {
    [super magnifyWithEvent:e];
  }
}
- (void)turnScene {
  dispatch_block_t turn = ^{
    self->_scene.yaw = -0.55;   // to the left, and tilted back
    self->_scene.pitch = 0.3;
    self->_scene.zoom = 1;
    self->_scene.pan = CGPointZero;
  };
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    turn();
  } else {
    [_scene animate:turn];
  }
}
@end
