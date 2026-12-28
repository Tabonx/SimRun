// layerscene.m — see layerscene.h. The scene is built from the mirror's nodes (their properties) and laid out with the
// mirror's flat layers (where each one is on the screen: -convertRect:toLayer:, which knows every transform).
#import "layerscene.h"
#import "layermirror.h"

@interface SRScenePlane : NSObject
@property (copy) NSNumber *nid;
@property (strong) CATransformLayer *holder;   // the layer's geometry; holds the plane, then its sublayers' holders
@property (strong) CALayer *plane;             // flat, the size of the layer: the skin and the outline, clipped by hand
@property (strong) CALayer *skin;              // the layer's look, faded by hand
@property (strong) CALayer *standIn;
@property (strong) CALayer *outline;
@property (strong) CALayer *clip;              // the plane's mask while a superlayer clips it
@property NSInteger level, order;              // order: drawing order; -1 if not laid out (hidden)
@property CGFloat opacity;
@property BOOL clippedAway;
@end
@implementation SRScenePlane
@end

static const CGFloat kLeastZoom = 0.1, kMostZoom = 16;
static const CGFloat kYaw = 15 * M_PI / 180, kPitch = 5 * M_PI / 180;   // as Xcode turns it at first

@implementation SRLayerScene {
  SRLayerMirror *_mirror;
  NSMutableDictionary<NSNumber *, SRScenePlane *> *_planes;
  CATransformLayer *_camera;
  CGSize _viewSize;
  NSInteger _order;
  BOOL _animating;          // inside -animate:
}

- (instancetype)initWithMirror:(SRLayerMirror *)mirror {
  if (!(self = [super init])) {
    return nil;
  }
  _mirror = mirror;
  _planes = [NSMutableDictionary dictionary];
  _camera = [CATransformLayer layer];
  _zoom = 1;
  _clipsContent = YES;
  _showsWireframes = YES;
  [self build];
  return self;
}
- (CALayer *)cameraLayer {
  return _camera;
}

// ---------------------------------------------------------------- building
- (SRScenePlane *)planeFor:(NSNumber *)nid {
  SRScenePlane *p = _planes[nid];
  if (p) {
    return p;
  }
  SRMirrorNode *n = _mirror.nodes[nid];
  if (!n) {
    return nil;
  }
  p = [SRScenePlane new];
  p.nid = nid;
  p.holder = [CATransformLayer layer];
  p.plane = [CALayer layer];
  p.plane.anchorPoint = CGPointZero;
  p.skin = SRNewMirrorLayer(n.props[@"kind"] ?: @"layer");
  if ([p.skin isKindOfClass:CATransformLayer.class]) {
    p.skin = [CALayer layer];   // draws nothing itself
  }
  p.skin.anchorPoint = CGPointZero;
  p.skin.position = CGPointZero;
  p.outline = [CALayer layer];
  p.outline.anchorPoint = CGPointZero;
  p.plane.sublayers = @[ p.skin, p.outline ];
  p.order = -1;
  _planes[nid] = p;
  return p;
}

- (void)configure:(SRScenePlane *)p {
  SRMirrorNode *n = _mirror.nodes[p.nid];
  NSDictionary *props = n.props;
  BOOL screen = [p.nid isEqual:@1];
  CATransformLayer *h = p.holder;
  if (screen) {   // y down, as the app's
    h.bounds = n.layer.bounds;
    h.position = n.layer.position;
    h.geometryFlipped = YES;
  }
  else {
    SRApplyGeometry(h, props, NO);
    h.hidden = [props[@"hidden"] boolValue];
  }
  CGRect b = h.bounds;
  p.plane.position = b.origin;
  p.plane.bounds = (CGRect){ CGPointZero, b.size };
  p.skin.bounds = p.plane.bounds;
  if (screen) {
    p.skin.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
  } else {
    SRApplyAppearance(p.skin, props, NO);
    p.skin.contents = (__bridge id)[_mirror imageNamed:props[@"contentsImage"]];
  }
  // Liquid Glass's SDF layers only mean something composited with their siblings (the glass filters find them by name);
  // on a plane of their own they would draw their raw distance field
  NSString *kind = props[@"kind"];
  p.skin.hidden = [kind isEqual:@"sdf"] || [kind isEqual:@"sdfElement"];
  CALayer *standIn = SRUpdateStandIn(p.skin, p.standIn, props);
  if (standIn != p.standIn) {
    p.standIn = standIn;
    p.skin.sublayers = standIn ? @[ standIn ] : nil;
  }
  p.outline.bounds = p.plane.bounds;
  [self styleOutline:p];
}

- (void)styleOutline:(SRScenePlane *)p {
  BOOL selected = [p.nid isEqual:_selectedNode], marked = selected || [p.nid isEqual:_hoveredNode];
  p.outline.hidden = !_showsWireframes && !marked;
  p.outline.borderWidth = selected ? 2 : marked ? 1 : 0.5;
  p.outline.borderColor = marked ? NSColor.systemBlueColor.CGColor : [NSColor colorWithWhite:0.45 alpha:0.7].CGColor;
  p.outline.backgroundColor = selected ? [NSColor.systemBlueColor colorWithAlphaComponent:0.15].CGColor : nil;
}

- (void)restructure:(SRScenePlane *)p {
  NSMutableArray *subs = [NSMutableArray arrayWithObject:p.plane];
  for (NSNumber *c in _mirror.nodes[p.nid].props[@"sublayers"]) {
    SRScenePlane *cp = [self planeFor:c];
    if (cp) {
      [subs addObject:cp.holder];
    }
  }
  if (![p.holder.sublayers isEqualToArray:subs]) {
    p.holder.sublayers = subs;
  }
}

- (void)build {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  for (NSNumber *nid in _mirror.nodes) {
    [self configure:[self planeFor:nid]];
  }
  for (SRScenePlane *p in _planes.allValues) {
    [self restructure:p];
  }
  _camera.sublayers = @[ _planes[@1].holder ];
  [self placeAll];
  CGFloat h = _mirror.rootLayer.bounds.size.height ?: 800;
  _spacing = MAX(3, MIN(30, h / MAX(_levels, 1)));   // deep trees get thin slices
  _topLevel = _levels - 1;
  [self placeAll];
  [CATransaction commit];
}

// ---------------------------------------------------------------- depth, opacity and clipping
- (void)placeAll {
  _order = 0;
  _levels = 0;
  for (SRScenePlane *p in _planes.allValues) {
    p.order = -1;
  }
  [self place:@1 parentLevel:0 opacity:1 clip:CGRectNull placed:[NSMutableArray array]];
  [self showPlanes];
}
- (BOOL)showsCopy {
  return !_yaw && !_pitch && _clipsContent && _topLevel >= _levels - 1;
}
- (void)showPlanes {
  BOOL copy = self.showsCopy;
  if (!copy) {
    [_mirror.rootLayer removeFromSuperlayer];
  } else if (_mirror.rootLayer.superlayer != _camera) {
    [_camera insertSublayer:_mirror.rootLayer atIndex:0];
  }
  for (SRScenePlane *p in _planes.allValues) {
    p.plane.hidden = p.clippedAway || p.level > _topLevel;
    p.skin.opacity = copy ? 0 : p.opacity;
  }
}

- (void)place:(NSNumber *)nid parentLevel:(NSInteger)parentLevel opacity:(CGFloat)opacity clip:(CGRect)clip
       placed:(NSMutableArray<NSArray *> *)placed {
  SRScenePlane *p = _planes[nid];
  SRMirrorNode *n = _mirror.nodes[nid];
  if (!p || !n) {
    return;
  }
  NSDictionary *props = n.props;
  BOOL screen = [nid isEqual:@1];
  if (!screen && [props[@"hidden"] boolValue]) {
    return;   // nothing under a hidden layer shows
  }
  CALayer *root = _mirror.rootLayer;
  CGRect r = screen ? n.layer.bounds : [n.layer convertRect:n.layer.bounds toLayer:root];

  // one level above the superlayer, and above every earlier plane this one overlaps; planes that only touch (a
  // fraction of a point, as fractional frames and separators do) don't count
  CGRect test = CGRectInset(r, 0.5, 0.5);
  NSInteger level = screen ? 0 : parentLevel + 1;
  if (!screen && !CGRectIsEmpty(test)) {
    for (NSArray *q in placed) {
      NSInteger ql = [q[1] integerValue];
      if (ql >= level && CGRectIntersectsRect([q[0] rectValue], test)) {
        level = ql + 1;
      }
    }
  }
  if (!CGRectIsEmpty(test)) {
    [placed addObject:@[ [NSValue valueWithRect:test], @(level) ]];
  }
  p.level = level;
  p.order = _order++;
  _levels = MAX(_levels, level + 1);
  p.holder.zPosition = screen ? 0 : (level - parentLevel) * _spacing;

  // opacity, multiplied down the tree (the planes aren't flattened into their superlayers)
  p.opacity = opacity * (props[@"opacity"] ? [props[@"opacity"] doubleValue] : 1);

  // a superlayer's masksToBounds, by hand: the plane masked to the part of it that shows
  p.clippedAway = NO;
  p.plane.mask = nil;
  if (_clipsContent && !CGRectIsNull(clip)) {
    if (CGRectIsEmpty(CGRectIntersection(clip, r))) {
      p.clippedAway = YES;
    } else {
      CGRect local = [n.layer convertRect:clip fromLayer:root];
      local = CGRectOffset(local, -n.layer.bounds.origin.x, -n.layer.bounds.origin.y);   // plane coordinates
      if (!CGRectContainsRect(local, p.plane.bounds)) {
        if (!p.clip) {
          p.clip = [CALayer layer];
          p.clip.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
        }
        p.clip.frame = local;
        p.plane.mask = p.clip;
      }
    }
  }
  CGRect childClip = clip;
  if (screen || [props[@"masksToBounds"] boolValue]) {
    childClip = CGRectIsNull(clip) ? r : CGRectIntersection(clip, r);
  }
  for (NSNumber *c in [_mirror backToFront:nid]) {
    [self place:c parentLevel:level opacity:p.opacity clip:childClip placed:placed];
  }
}

// ---------------------------------------------------------------- camera
- (void)layoutInSize:(CGSize)size {
  if (_viewSize.width && size.width && _viewSize.width != size.width) {   // the window has another size
    CGFloat grown = size.width / _viewSize.width;
    _zoom *= grown;
    _pan = CGPointMake(_pan.x * grown, _pan.y * grown);
  }
  _viewSize = size;
  [CATransaction begin];
  if (!_animating) {
    [CATransaction setDisableActions:YES];
  }
  _camera.bounds = (CGRect){ CGPointZero, _mirror.rootLayer.bounds.size };
  _camera.position = CGPointMake(size.width / 2 + _pan.x, size.height / 2 + _pan.y);   // layer coordinates: y up
  CATransform3D t = CATransform3DMakeScale(_zoom, _zoom, _zoom);
  t = CATransform3DRotate(t, _pitch, 1, 0, 0);
  t = CATransform3DRotate(t, _yaw, 0, 1, 0);
  _camera.transform = t;
  _camera.sublayerTransform = CATransform3DMakeTranslation(0, 0, -self.depth / 2);   // turn about the middle of the stack
  [CATransaction commit];
}
- (CGFloat)depth {
  return MAX(_levels - 1, 0) * _spacing;
}
- (void)fit {
  CGSize screen = _mirror.rootLayer.bounds.size;
  CGFloat width = fabs(cos(_yaw)) * screen.width + fabs(sin(_yaw)) * self.depth;
  CGFloat behind = fabs(sin(_yaw)) * screen.width + fabs(cos(_yaw)) * self.depth;
  CGFloat height = fabs(cos(_pitch)) * screen.height + fabs(sin(_pitch)) * behind;
  if (width && height && _viewSize.width && _viewSize.height) {
    _zoom = MIN(_viewSize.width / width, _viewSize.height / height) * (_yaw || _pitch ? 0.9 : 1);
  }
  _pan = CGPointZero;
  [self layoutInSize:_viewSize];
}
- (void)turn:(BOOL)turned {
  self.yaw = turned ? kYaw : 0;
  self.pitch = turned ? kPitch : 0;
  [self fit];
}
- (void)zoomTo:(CGFloat)zoom at:(CGPoint)p {
  zoom = MAX(kLeastZoom, MIN(kMostZoom, zoom));
  CGFloat grown = zoom / _zoom;
  CGPoint middle = CGPointMake(_viewSize.width / 2, _viewSize.height / 2);
  _zoom = zoom;
  self.pan = CGPointMake(p.x + (middle.x + _pan.x - p.x) * grown - middle.x, p.y + (middle.y + _pan.y - p.y) * grown - middle.y);
}
- (void)lookAs:(SRLayerScene *)other {
  _viewSize = other->_viewSize;
  _zoom = other.zoom;
  self.spacing = other.spacing;
  self.yaw = other.yaw;
  self.pitch = other.pitch;
  self.pan = other.pan;
}

- (void)look:(void (^)(void))change {
  [CATransaction begin];
  if (!_animating) {
    [CATransaction setDisableActions:YES];
  }
  BOOL copy = self.showsCopy;
  change();
  if (copy != self.showsCopy) {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self showPlanes];
    [CATransaction commit];
  }
  [self layoutInSize:_viewSize];
  [CATransaction commit];
}
- (void)setYaw:(CGFloat)v {
  [self look:^{
    self->_yaw = v;
  }];
}
- (void)setPitch:(CGFloat)v {
  [self look:^{
    self->_pitch = MAX(-M_PI_2, MIN(M_PI_2, v));
  }];
}
- (void)setPan:(CGPoint)v {
  _pan = v;
  [self layoutInSize:_viewSize];
}
- (void)setSpacing:(CGFloat)v {
  [self look:^{
    self->_spacing = MAX(1, v);
    [self placeAll];
  }];
}
- (void)setClipsContent:(BOOL)on {
  [self look:^{
    self->_clipsContent = on;
    [self placeAll];
  }];
}
- (void)setTopLevel:(NSInteger)v {
  [self look:^{
    self->_topLevel = v;
    [self showPlanes];
  }];
}
- (void)animate:(void (^)(void))changes {
  [CATransaction begin];
  [CATransaction setAnimationDuration:0.3];
  [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
  _animating = YES;
  changes();
  _animating = NO;
  [CATransaction commit];
}
- (void)style:(NSArray<SRScenePlane *> *)planes {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  for (SRScenePlane *p in planes) {
    [self styleOutline:p];
  }
  [CATransaction commit];
}
- (void)setShowsWireframes:(BOOL)on {
  _showsWireframes = on;
  [self style:_planes.allValues];
}
- (void)setSelectedNode:(NSNumber *)nid {
  NSNumber *old = _selectedNode;
  _selectedNode = [nid copy];
  [self style:[_planes objectsForKeys:@[ old ?: @0, nid ?: @0 ] notFoundMarker:[SRScenePlane new]]];
}
- (void)setHoveredNode:(NSNumber *)nid {
  NSNumber *old = _hoveredNode;
  _hoveredNode = [nid copy];
  [self style:[_planes objectsForKeys:@[ old ?: @0, nid ?: @0 ] notFoundMarker:[SRScenePlane new]]];
}

// ---------------------------------------------------------------- picking
- (NSArray<NSNumber *> *)nodesAtPoint:(CGPoint)pt {
  CALayer *view = _camera.superlayer;
  if (self.showsCopy) {
    return [_mirror nodesAtPoint:[_mirror.rootLayer convertPoint:pt fromLayer:view]];
  }
  NSMutableArray<SRScenePlane *> *hit = [NSMutableArray array];
  for (SRScenePlane *p in _planes.allValues) {
    if (p.order < 0 || p.plane.hidden || [p.nid isEqual:@1]) {
      continue;
    }
    CGPoint q = [p.plane convertPoint:pt fromLayer:view];   // where the line of sight meets the plane
    if ([p.plane containsPoint:q] && (!p.plane.mask || CGRectContainsPoint(p.plane.mask.frame, q))) {
      [hit addObject:p];
    }
  }
  int side = cos(_yaw) < 0 ? -1 : 1;   // seen from behind the lowest is in front
  [hit sortUsingComparator:^NSComparisonResult(SRScenePlane *a, SRScenePlane *b) {
    return [a.level != b.level ? @((b.level - a.level) * side) : @((b.order - a.order) * side) compare:@0];
  }];
  NSMutableArray *drawn = [NSMutableArray array], *clear = [NSMutableArray array];
  for (SRScenePlane *p in hit) {
    CGPoint q = [p.holder convertPoint:pt fromLayer:view];
    [[_mirror node:p.nid drawsAt:q opacity:p.opacity] ? drawn : clear addObject:p.nid];
  }
  return drawn.count || _showsWireframes ? [drawn arrayByAddingObjectsFromArray:clear] : @[];
}
- (CGPoint)screenPointAt:(CGPoint)p ofNode:(NSNumber *)nid {
  CALayer *root = _mirror.rootLayer;
  CGPoint q = [_planes[nid].holder convertPoint:p fromLayer:_camera.superlayer];
  return [_mirror.nodes[nid].layer convertPoint:q toLayer:root];
}

// ---------------------------------------------------------------- offscreen
+ (NSData *)PNGOfMirror:(SRLayerMirror *)mirror size:(CGSize)size {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  SRLayerScene *scene = [[SRLayerScene alloc] initWithMirror:mirror];
  CALayer *view = [CALayer layer];
  view.frame = (CGRect){ CGPointZero, size };
  view.backgroundColor = [NSColor colorWithWhite:0.93 alpha:1].CGColor;
  [view addSublayer:scene.cameraLayer];
  [scene layoutInSize:size];
  [scene turn:YES];
  [CATransaction commit];
  return SRRenderPNG(view);
}
@end
