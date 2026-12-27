// layers.m — see layers.h.
#import "layers.h"
#import "layercanvas.h"
#import "layerinspector.h"
#import "layermirror.h"
#import "layerscene.h"
#import "layertree.h"
#import "session/scriptrun.h"
#import "session/session.h"
#import "session/stateview.h"

static const NSTimeInterval kElementTakes = 8;
typedef NS_ENUM(NSInteger, SRLook) { SRLookLive, SRLookFlat, SRLook3D };

@implementation SRLayersView {
  __weak SRSession *_session;
  BOOL _ended;
  id _token;
  SRLayerMirror *_mirror;      // the live copy, or the one held in 2D and 3D
  SRLayerScene *_scene;        // in 2D and 3D
  NSDate *_heldAt;
  NSUInteger _missed;          // updates since then
  NSNumber *_selected;
  NSValue *_where;             // on the screen, if it was picked there
  SRLayerCanvas *_canvas;
  SRLayerTree *_tree;
  SRLayerInspector *_attributes;
  NSSegmentedControl *_look, *_zoom;
  NSButton *_pick, *_refresh, *_clip, *_outlines, *_copy;
  NSSlider *_spacing, *_levels;
  NSArray<NSView *> *_switches;
  NSTextField *_status;
  NSView *_last;
  NSArray<NSView *> *_content;   // of a copy, live or not
  NSLayoutConstraint *_filled;   // to the bottom, by a copy
  NSMutableArray<NSMutableDictionary *> *_edits;   // { id, key, from, to }
}

- (NSButton *)check:(NSString *)title action:(SEL)action tip:(NSString *)tip {
  NSButton *b = [NSButton checkboxWithTitle:title target:self action:action];
  b.state = NSControlStateValueOn;
  b.toolTip = tip;
  b.controlSize = NSControlSizeSmall;
  b.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
  return b;
}
- (NSSlider *)slider:(NSString *)label action:(SEL)action {
  NSSlider *slider = [NSSlider sliderWithTarget:self action:action];
  slider.controlSize = NSControlSizeSmall;
  slider.toolTip = slider.accessibilityLabel = label;
  return slider;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _edits = [NSMutableArray array];
  _canvas = [SRLayerCanvas new];
  _tree = [SRLayerTree new];
  _attributes = [SRLayerInspector new];
  _look = [NSSegmentedControl segmentedControlWithLabels:@[ @"Live", @"2D", @"3D" ] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(lookChanged:)];
  _look.accessibilityLabel = @"Look at";
  _look.selectedSegment = SRLookLive;
  [_look setToolTip:@"The app itself, as it runs" forSegment:SRLookLive];
  [_look setToolTip:@"The layers as they are now, to zoom into. The app goes on" forSegment:SRLookFlat];
  [_look setToolTip:@"The layers as they are now, spread out. The app goes on" forSegment:SRLook3D];
  _pick = [NSButton buttonWithTitle:@"Pick" image:[NSImage imageWithSystemSymbolName:@"scope" accessibilityDescription:nil] target:self action:@selector(pickChanged:)];
  _pick.buttonType = NSButtonTypePushOnPushOff;
  _pick.accessibilityLabel = @"Pick";   // not the symbol's
  _pick.toolTip = @"Select layers by clicking them on the screen, once more for the next one below";
  _refresh = [NSButton buttonWithTitle:@"Refresh" target:self action:@selector(refresh:)];
  _refresh.toolTip = @"The layers as they are now";
  NSMutableArray *images = [NSMutableArray array];
  NSArray *zooms = @[ @[ @"minus.magnifyingglass", @"Zoom Out" ], @[ @"1.magnifyingglass", @"Actual Size" ], @[ @"plus.magnifyingglass", @"Zoom In" ], @[ @"arrow.up.left.and.down.right.magnifyingglass", @"Fit" ] ];
  for (NSArray<NSString *> *zoom in zooms) {
    [images addObject:[NSImage imageWithSystemSymbolName:zoom[0] accessibilityDescription:zoom[1]]];
  }
  _zoom = [NSSegmentedControl segmentedControlWithImages:images trackingMode:NSSegmentSwitchTrackingMomentary target:self action:@selector(zoomed:)];
  _zoom.accessibilityLabel = @"Zoom";
  _zoom.controlSize = NSControlSizeSmall;
  for (NSUInteger i = 0; i < zooms.count; i++) {
    [_zoom setToolTip:zooms[i][1] forSegment:(NSInteger)i];
  }
  _spacing = [self slider:@"Space between the layers" action:@selector(spacingChanged:)];
  _spacing.minValue = 2;
  _spacing.maxValue = 60;
  _levels = [self slider:@"Hide the layers in front" action:@selector(levelsChanged:)];
  _clip = [self check:@"Clip" action:@selector(clipChanged:) tip:@"Hide what a superlayer clips (masksToBounds)"];
  _outlines = [self check:@"Outlines" action:@selector(outlinesChanged:) tip:@"An outline around every layer"];
  _switches = @[ SRInspectorLine(@[ _zoom, _clip, _outlines ]), SRInspectorLine(@[ SRInspectorNote(@"Space"), _spacing, SRInspectorNote(@"Layers"), _levels ]) ];
  _status = SRInspectorNote(@"");
  _last = SRInspectorLine(@[ SRInspectorNote(@"Changes last until the app draws it again.") ]);
  __weak SRLayersView *weakSelf = self;
  _copy = SRBlockButton(@"Copy for Agent", ^{
    weakSelf.onCopy();
  });
  NSBox *line = [NSBox new];
  line.boxType = NSBoxSeparator;
  _content = @[ _tree.view, line, _attributes.view, _last ];
  NSStackView *stack = [NSStackView stackViewWithViews:@[ SRInspectorLine(@[ _look, _pick, _refresh ]), _switches[0], _switches[1], SRInspectorLine(@[ _status ]), _tree.view, line, _attributes.view, _last, SRInspectorLine(@[ _copy ]) ]];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = NSLayoutAttributeLeading;
  stack.spacing = 10;
  stack.edgeInsets = NSEdgeInsetsMake(14, 0, SRInspectorMargin, 0);
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:stack];
  _filled = [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor];
  NSLayoutConstraint *share = [_tree.view.heightAnchor constraintEqualToAnchor:_attributes.view.heightAnchor multiplier:0.9];
  share.priority = NSLayoutPriorityDefaultHigh;
  NSMutableArray *constraints = [@[
    [stack.topAnchor constraintEqualToAnchor:self.topAnchor], [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor], [stack.bottomAnchor constraintLessThanOrEqualToAnchor:self.bottomAnchor], share,
    [_tree.view.heightAnchor constraintGreaterThanOrEqualToConstant:160], [_attributes.view.heightAnchor constraintGreaterThanOrEqualToConstant:200],
    [_spacing.widthAnchor constraintEqualToAnchor:_levels.widthAnchor],
  ] mutableCopy];
  for (NSView *view in stack.arrangedSubviews) {
    [constraints addObject:[view.widthAnchor constraintEqualToAnchor:stack.widthAnchor]];
  }
  [NSLayoutConstraint activateConstraints:constraints];
  _canvas.onSelect = ^(NSNumber *nid, CGPoint where) {
    [weakSelf select:nid at:[NSValue valueWithPoint:where]];
  };
  _canvas.onZoom = ^{
    [weakSelf hold];
    [weakSelf turned];
  };
  _canvas.onTurn = ^{
    [weakSelf turned];
  };
  _tree.onSelect = ^(NSNumber *nid) {
    [weakSelf show:nid at:nil];
  };
  _attributes.onEdit = ^(NSNumber *nid, NSString *key, id value) {
    [weakSelf set:key to:value of:nid];
  };
  [_attributes showNode:nil of:nil];
  [self showState];
  return self;
}
- (BOOL)scrolls {
  return YES;
}

// ---------------------------------------------------------------- the run
- (void)show:(SRSession *)session {
  _ended = !session;
  if (session != _session && session) {   // the last layers of one that has ended stay until then
    [self stop];
    _session = session;
    [_edits removeAllObjects];
    [self take:nil];
    [self start];
  }
  [self showState];
}
- (void)setShown:(BOOL)shown {
  [super setShown:shown];
  if (shown) {
    [self start];
  } else {
    [self stop];
  }
}
- (void)start {
  SRSession *s = _session;
  if (!self.shown || _token || !s.takesScripts) {
    return;
  }
  if (!s.usable) {
    __weak SRLayersView *weakSelf = self;
    __weak SRSession *weakSession = s;
    [s whenUsable:^{
      SRLayersView *view = weakSelf;
      if (view && view->_session == weakSession) {
        [view start];
      }
    }];
    return;
  }
  __weak SRLayersView *weakSelf = self;
  _token = [s addLayerObserver:^(SRLayerMirror *mirror, NSDictionary *changes) {
    [weakSelf mirror:mirror changed:changes];
  }];
  if (_token) {
    [s showOver:_canvas];
  }
  [self showState];
}
// The app's screen shows again, and the app sends no more.
- (void)stop {
  [self leaveModes];
  [_session removeLayerObserver:_token];
  _token = nil;
}
- (void)leaveModes {
  _pick.state = NSControlStateValueOff;
  _canvas.picks = NO;
  [self letGo];
  [_canvas removeFromSuperview];
}

- (void)mirror:(SRLayerMirror *)mirror changed:(NSDictionary *)changes {
  if (!changes) {   // the app went away
    _token = nil;
    [self leaveModes];
    [self showState];
    return;
  }
  if (_scene) {
    _missed += changes.count > 0;
    [self showState];
    return;
  }
  if (mirror != _mirror) {
    [self take:mirror];
  } else {
    [_tree mirrorChanged:changes];
    if (_selected && !mirror.nodes[_selected]) {
      [self select:nil at:nil];
    } else if (_selected && ([changes[@"full"] isEqual:@YES] || changes[@"changed"][_selected])) {
      [_attributes showNode:_selected of:_mirror];
    }
    [_canvas refit];
  }
  [self showState];
}
// Shows another copy: the first one, or the live one again.
- (void)take:(SRLayerMirror *)mirror {
  _mirror = mirror;
  _canvas.mirror = mirror;
  _tree.mirror = mirror;
  BOOL there = _selected && mirror.nodes[_selected];
  [self select:there ? _selected : nil at:there ? _where : nil];
}

// ---------------------------------------------------------------- looking around in the layers of one moment
- (void)lookChanged:(id)sender {
  [self look:_look.selectedSegment];
}
- (void)look:(SRLook)look {
  if (look == SRLookLive) {
    [self letGo];
    [self take:_session.layerMirror];
  } else {
    [self hold];
    [_canvas turn:look == SRLook3D];
  }
  [self turned];
}
- (void)turned {
  _look.selectedSegment = !_scene ? SRLookLive : _scene.yaw || _scene.pitch ? SRLook3D : SRLookFlat;
  [self showState];
}
// The session is given a clone to stream into, so this copy stays as it is; its animations are paused where they are.
- (void)hold {
  if (_scene || !_mirror || !_token) {
    return;
  }
  [_session detachLayerMirror];
  _missed = 0;
  _heldAt = [NSDate date];
  CALayer *root = _mirror.rootLayer;
  CFTimeInterval now = [root convertTime:CACurrentMediaTime() fromLayer:nil];
  root.speed = 0;
  root.timeOffset = now;
  _scene = [[SRLayerScene alloc] initWithMirror:_mirror];
  _scene.clipsContent = _clip.state == NSControlStateValueOn;
  _scene.showsWireframes = _outlines.state == NSControlStateValueOn;
  _scene.selectedNode = _selected;
  _spacing.doubleValue = _scene.spacing;
  _levels.maxValue = _scene.levels - 1;
  _levels.doubleValue = _levels.maxValue;
  _canvas.scene = _scene;
  [_scene fit];
}
- (void)letGo {
  _canvas.scene = _scene = nil;
  _look.selectedSegment = SRLookLive;
}
- (void)refresh:(id)sender {
  SRLayerScene *before = _scene;
  [self letGo];
  [self take:_session.layerMirror];
  [self hold];
  [_scene lookAs:before];
  _spacing.doubleValue = _scene.spacing;
  [self turned];
}
- (void)pickChanged:(id)sender {
  _canvas.picks = _pick.state == NSControlStateValueOn;
}
- (void)zoomed:(id)sender {
  switch (_zoom.selectedSegment) {
    case 0:
      [_canvas zoomOut];
      break;
    case 1:
      [_canvas actualSize];
      break;
    case 2:
      [_canvas zoomIn];
      break;
    default:
      [_canvas fit];
  }
}
- (void)spacingChanged:(id)sender {
  _scene.spacing = _spacing.doubleValue;
}
- (void)levelsChanged:(id)sender {
  _scene.topLevel = lround(_levels.doubleValue);
}
- (void)clipChanged:(id)sender {
  _scene.clipsContent = _clip.state == NSControlStateValueOn;
}
- (void)outlinesChanged:(id)sender {
  _scene.showsWireframes = _outlines.state == NSControlStateValueOn;
}

// ---------------------------------------------------------------- selection and edits
- (void)select:(NSNumber *)nid at:(NSValue *)where {
  [_tree selectNode:nid];
  [self show:nid at:where];
}
- (void)show:(NSNumber *)nid at:(NSValue *)where {
  _selected = _canvas.selected = nid;
  _where = where;
  [_attributes showNode:nid of:_mirror];
}
- (id)value:(NSString *)key of:(NSNumber *)nid {
  NSDictionary *props = _mirror.nodes[nid].props;
  NSArray *bounds = props[@"bounds"];
  return ![key isEqual:@"size"] ? props[key] : bounds.count == 4 ? @[ bounds[2], bounds[3] ] : nil;
}
- (void)set:(NSString *)key to:(id)value of:(NSNumber *)nid {
  id before = [self value:key of:nid] ?: NSNull.null;
  if ([_session editLayer:nid key:key value:value]) {
    NSMutableDictionary *edit = [_edits filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"id == %@ AND key == %@", nid, key]].firstObject;
    if (!edit) {
      edit = [@{ @"id": nid, @"key": key, @"from": before } mutableCopy];
      [_edits addObject:edit];
    }
    edit[@"to"] = value ?: NSNull.null;
  }
  __weak SRLayersView *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{   // the app may have refused it, without a word
    SRLayersView *s = weakSelf;
    if (s && [s->_selected isEqual:nid]) {
      [s->_attributes showNode:nid of:s->_mirror];
    }
  });
}

// ---------------------------------------------------------------- what it says
- (void)showState {
  SRSession *s = _session;
  BOOL live = _token && _mirror;
  _attributes.editable = live && !_scene && s.inControl;
  _last.hidden = !_attributes.editable;
  for (NSView *v in _content) {
    v.hidden = !_mirror || (v == _last && _last.hidden);
  }
  _filled.active = _mirror != nil;
  _look.enabled = _pick.enabled = live;
  _pick.hidden = _scene != nil;
  _refresh.hidden = !_scene;
  _spacing.enabled = _look.selectedSegment == SRLook3D;
  for (NSView *v in _switches) {
    v.hidden = !_scene;
  }
  NSString *text = _ended || !s ? @"The app has ended." : !s.takesScripts ? @"It takes no commands (SCRIPT_DISABLE), so its layers can’t be read." : s.suspended ? @"The app is suspended. Its layers show once it goes on."
                 : @"Waiting for the app…";
  if (_scene) {
    text = [@"As it was at " stringByAppendingString:[NSDateFormatter localizedStringFromDate:_heldAt dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle]];
    if (_missed) {
      text = [text stringByAppendingString:@". The app has changed since."];
    }
  } else if (live) {
    text = [NSString stringWithFormat:@"%lu layers", (unsigned long)_mirror.nodeCount];
  } else if (_mirror && _ended) {
    text = @"The app has ended. These are the last layers it was seen with.";
  }
  if (![_status.stringValue isEqual:text]) {
    _status.stringValue = text;
  }
}

static NSString *Shown(id value) {
  if ([value isKindOfClass:NSArray.class]) {
    NSMutableArray *parts = [NSMutableArray array];
    for (id one in value) {
      [parts addObject:Shown(one)];
    }
    return [NSString stringWithFormat:@"[%@]", [parts componentsJoinedByString:@", "]];
  }
  return [value isKindOfClass:NSNumber.class] ? [NSString stringWithFormat:@"%g", round([value doubleValue] * 100) / 100] : @"default";
}
static NSString *Place(CGRect r) {
  return [NSString stringWithFormat:@"x %@, y %@, %@ × %@", Shown(@(r.origin.x)), Shown(@(r.origin.y)), Shown(@(r.size.width)), Shown(@(r.size.height))];
}
- (NSString *)nameOf:(NSNumber *)nid {
  NSDictionary *p = _mirror.nodes[nid].props;
  return SRReadableClassName(p[@"view"] ?: p[@"class"]);
}
- (void)describeForAgent:(void (^)(NSString *))done {
  NSDictionary *p = _selected ? _mirror.nodes[_selected].props : nil;
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  CGRect r = p ? [_mirror screenRectOfNode:_selected] : CGRectNull;
  if (p) {
    NSMutableArray *path = [NSMutableArray array];
    NSString *controller = nil;
    for (NSNumber *nid in [_tree pathOf:_selected]) {
      NSString *of = _mirror.nodes[nid].props[@"viewController"];
      if (of) {   // above its view there is only what holds it
        controller = SRReadableClassName(of);
        [path removeAllObjects];
      }
      [path addObject:[self nameOf:nid]];
    }
    [lines addObject:[NSString stringWithFormat:@"The layer: %@, #%@ in `simrun inspect`, %@", [self nameOf:_selected], _selected, Place(r)]];
    if (controller) {
      [lines addObject:[@"Its view controller: " stringByAppendingString:controller]];
    }
    if (path.count > 1) {
      [lines addObject:[@"Its place in the tree: " stringByAppendingString:[path componentsJoinedByString:@" > "]]];
    }
    if (_scene && _missed) {
      [lines addObject:[NSString stringWithFormat:@"The layer is as it was at %@. The app has changed since, and the element is the one there now.", _heldAt]];
    }
  }
  NSMutableArray *changed = [NSMutableArray array];
  for (NSDictionary *edit in _edits) {
    NSNumber *nid = edit[@"id"];
    NSString *now = !_mirror.nodes[nid] ? @"the layer is gone" : [@"now " stringByAppendingString:Shown([self value:edit[@"key"] of:nid])];
    [changed addObject:[NSString stringWithFormat:@"%@ #%@: %@ from %@ to %@ (%@)", [self nameOf:nid], nid, edit[@"key"], Shown(edit[@"from"]), Shown(edit[@"to"]), now]];
  }
  if (changed.count) {
    [changed insertObject:@"Changed by hand in the running app, not in its code:" atIndex:0];
  }
  NSString *where = _where ? [NSString stringWithFormat:@"A person has clicked on the app’s screen at %@, %@.", Shown(@(round(_where.pointValue.x))), Shown(@(round(_where.pointValue.y)))] : @"A person has selected a layer.";
  void (^finish)(NSDictionary *) = ^(NSDictionary *there) {
    NSDictionary *element = there[@"element"], *f = element[@"frame"];
    NSArray<NSString *> *texts = there[@"texts"];
    if (element) {
      NSString *value = [element[@"value"] length] ? [NSString stringWithFormat:@", value “%@”", element[@"value"]] : @"";
      [lines insertObject:[NSString stringWithFormat:@"The element there, for `simrun eval`: %@%@, %@", element[@"locator"], value,
                                                     Place(CGRectMake([f[@"x"] doubleValue], [f[@"y"] doubleValue], [f[@"width"] doubleValue], [f[@"height"] doubleValue]))] atIndex:0];
    } else if (p && !there) {
      [lines addObject:@"Its accessibility element couldn’t be read."];
    }
    if (texts.count) {
      [lines addObject:[@"Texts in it: " stringByAppendingString:[texts componentsJoinedByString:@", "]]];
    }
    if (p) {
      [lines insertObject:where atIndex:0];
    }
    [lines addObjectsFromArray:changed];
    done(lines.count ? [lines componentsJoinedByString:@"\n"] : nil);
  };
  if (CGRectIsNull(r)) {
    finish(@{});
  } else if (!_token || _session.suspended) {
    finish(nil);
  } else {
    [self elementIn:r at:_where then:finish];
  }
}
// The accessibility element at the point, else the one that the frame is in or that is alone in it, and what others in it are
// called: the layers have only pictures of the text.
- (void)elementIn:(CGRect)r at:(NSValue *)where then:(void (^)(NSDictionary *there))done {
  NSString *point = where ? [NSString stringWithFormat:@"[%f, %f]", where.pointValue.x, where.pointValue.y] : @"null";
  NSString *source = [NSString stringWithFormat:@"const [x, y, w, h] = [%f, %f, %f, %f], point = %@;\n"
                                                 "const middle = ({ x, y, width, height }) => [x + width / 2, y + height / 2];\n"
                                                 "const inside = (await app.ax.elements()).filter(({ frame }) => { const [a, b] = middle(frame); return a >= x && a <= x + w && b >= y && b <= y + h; });\n"
                                                 "let element = await app.ax.at(...(point ?? (inside.length === 1 ? middle(inside[0].visibleFrame) : [x + w / 2, y + h / 2])));\n"
                                                 "const { frame: f } = element ?? {};\n"
                                                 "if (f && !point && inside.length !== 1 && !(f.x <= x + 1 && f.y <= y + 1 && f.x + f.width >= x + w - 1 && f.y + f.height >= y + h - 1)) { element = undefined; }\n"
                                                 "const texts = inside.filter(e => e.ref !== element?.ref).flatMap(e => [e.name, e.value]).filter(t => typeof t === 'string' && t);\n"
                                                 "return { element, texts: texts.length > 10 ? [] : texts.map(t => JSON.stringify(t.slice(0, 200))) };",
                                                r.origin.x, r.origin.y, r.size.width, r.size.height, point];
  __block BOOL answered = NO;
  void (^answer)(NSString *) = ^(NSString *result) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (answered) {
        return;
      }
      answered = YES;
      id there = result ? [NSJSONSerialization JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:nil] : nil;
      done([there isKindOfClass:NSDictionary.class] ? there : nil);
    });
  };
  SRScriptRun *run = [_session runScript:source flags:SR_SCRIPT_FLAG_JSON output:^(NSString *key, NSString *text) {
    if (![@[ @"log", @"warning" ] containsObject:key]) {
      answer([key isEqual:@"result"] ? text : nil);
    }
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, run ? (int64_t)(kElementTakes * NSEC_PER_SEC) : 0), dispatch_get_main_queue(), ^{
    [run cancel:nil];
    answer(nil);
  });
}
@end
