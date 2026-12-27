// layers.m — see layers.h.
#import "layers.h"
#import "layercanvas.h"
#import "layerfreeze.h"
#import "layerinspector.h"
#import "layermirror.h"
#import "layerscene.h"
#import "layertree.h"
#import "session/scriptrun.h"
#import "session/session.h"
#import "session/stateview.h"

static const NSTimeInterval kTextsTake = 8;

@implementation SRLayersView {
  __weak SRSession *_session;
  BOOL _ended;
  id _token;
  SRLayerMirror *_mirror;      // the live copy, or the frozen one
  SRLayerScene *_scene;        // in 3D
  NSNumber *_selected;
  SRLayerCanvas *_canvas;
  SRLayerTree *_tree;
  SRLayerInspector *_attributes;
  NSButton *_pick, *_threeD, *_freeze, *_clip, *_outlines, *_standIns, *_copy;
  NSSlider *_spacing;
  NSStackView *_switches;
  NSTextField *_status;
  NSView *_last;
  NSArray<NSView *> *_content;   // of a copy, live or not
  NSLayoutConstraint *_filled;   // to the bottom, by a copy
  NSMutableArray<NSMutableDictionary *> *_edits;   // { id, key, from, to }
  // Freezing (layerfreeze.h): armed, it counts down updates or time; frozen, the tab keeps the copy it had (the session
  // streams into a clone of it) until the freeze ends.
  NSPopover *_options;
  BOOL _frozen;
  NSInteger _updatesLeft;    // armed by updates: how many more (0: not armed by updates)
  NSTimer *_countdown;       // armed by time
  NSDate *_freezeAt, *_frozenAt;
  NSUInteger _missed;        // updates since it was frozen
}

- (NSButton *)toggle:(NSString *)title symbol:(NSString *)symbol action:(SEL)action tip:(NSString *)tip {
  NSButton *b = [NSButton buttonWithTitle:title image:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] target:self action:action];
  b.buttonType = NSButtonTypePushOnPushOff;
  b.accessibilityLabel = title;   // not the symbol's
  b.toolTip = tip;
  return b;
}
- (NSButton *)check:(NSString *)title action:(SEL)action tip:(NSString *)tip {
  NSButton *b = [NSButton checkboxWithTitle:title target:self action:action];
  b.state = NSControlStateValueOn;
  b.toolTip = tip;
  b.controlSize = NSControlSizeSmall;
  b.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
  return b;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _edits = [NSMutableArray array];
  _canvas = [SRLayerCanvas new];
  _tree = [SRLayerTree new];
  _attributes = [SRLayerInspector new];
  _pick = [self toggle:@"Pick" symbol:@"scope" action:@selector(pickChanged:) tip:@"Select views by clicking them on the screen"];
  _threeD = [self toggle:@"3D" symbol:@"cube" action:@selector(threeDChanged:) tip:@"Drag to turn, pinch to zoom, scroll to move, double-click to go back"];
  _freeze = [self toggle:@"Freeze" symbol:@"snowflake" action:@selector(freezeClicked:) tip:nil];
  _spacing = [NSSlider sliderWithValue:12 minValue:2 maxValue:60 target:self action:@selector(spacingChanged:)];
  _spacing.controlSize = NSControlSizeSmall;
  _spacing.toolTip = _spacing.accessibilityLabel = @"Space between the planes";
  _clip = [self check:@"Clip" action:@selector(clipChanged:) tip:@"Hide what a superlayer clips (masksToBounds)"];
  _outlines = [self check:@"Outlines" action:@selector(outlinesChanged:) tip:@"An outline around every layer"];
  _standIns = [self check:@"Stand-ins" action:@selector(standInsChanged:)
                      tip:@"Blue: contents that didn’t come across. Orange: layers the Mac can’t draw (other processes’, Metal, video)."];
  _switches = SRInspectorLine(@[ _spacing, _clip, _outlines, _standIns ]);
  _status = SRInspectorNote(@"");
  _last = SRInspectorLine(@[ SRInspectorNote(@"Changes last until the app draws it again.") ]);
  __weak SRLayersView *weakSelf = self;
  _copy = SRBlockButton(@"Copy for Agent", ^{
    weakSelf.onCopy();
  });
  NSBox *line = [NSBox new];
  line.boxType = NSBoxSeparator;
  _content = @[ _tree.view, line, _attributes.view, _last ];
  NSStackView *stack = [NSStackView stackViewWithViews:@[ SRInspectorLine(@[ _pick, _threeD, _freeze ]), _switches, SRInspectorLine(@[ _status ]), _tree.view, line, _attributes.view, _last, SRInspectorLine(@[ _copy ]) ]];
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
    [_spacing.widthAnchor constraintGreaterThanOrEqualToConstant:50],
  ] mutableCopy];
  for (NSView *view in stack.arrangedSubviews) {
    [constraints addObject:[view.widthAnchor constraintEqualToAnchor:stack.widthAnchor]];
  }
  [NSLayoutConstraint activateConstraints:constraints];
  _canvas.onSelect = ^(NSNumber *nid) {
    [weakSelf select:nid fromTree:NO];
  };
  _tree.onSelect = ^(NSNumber *nid) {
    [weakSelf select:nid fromTree:YES];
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
  [self disarm];
  [_options close];
  _frozen = NO;
  _frozenAt = nil;
  _pick.state = _threeD.state = NSControlStateValueOff;
  _canvas.picks = _canvas.showsCopy = NO;
  _canvas.scene = _scene = nil;
  [_canvas removeFromSuperview];
}

- (void)mirror:(SRLayerMirror *)mirror changed:(NSDictionary *)changes {
  if (!changes) {   // the app went away
    _token = nil;
    [self leaveModes];
    [self showState];
    return;
  }
  if (_frozen) {   // kept for when the freeze ends
    _missed += changes.count > 0;
    [self showState];
    return;
  }
  if (mirror != _mirror) {
    [self take:mirror];
  } else {
    [_scene updateWithChanges:changes];
    _spacing.doubleValue = _scene ? _scene.spacing : _spacing.doubleValue;   // the whole tree again may choose a new one
    [_tree mirrorChanged:changes];
    if (_selected && !mirror.nodes[_selected]) {
      [self select:nil fromTree:NO];
    } else if (_selected && ([changes[@"full"] isEqual:@YES] || changes[@"changed"][_selected])) {
      [_attributes showNode:_selected of:_mirror];
    }
    [_canvas refit];
  }
  if (_updatesLeft && changes.count && --_updatesLeft == 0) {
    [self freezeNow];
  }
  [self showState];
}
// Shows another copy: the first one, or the live one again after a freeze.
- (void)take:(SRLayerMirror *)mirror {
  _mirror = mirror;
  _mirror.showsPlaceholders = _standIns.state == NSControlStateValueOn;
  _canvas.mirror = mirror;
  _tree.mirror = mirror;
  if (_scene) {
    [self showSceneFrom:_scene];
  }
  [self select:mirror.nodes[_selected ?: @0] ? _selected : nil fromTree:NO];
}

// ---------------------------------------------------------------- the switches
- (void)pickChanged:(id)sender {
  _canvas.picks = _pick.state == NSControlStateValueOn;
}
- (void)threeDChanged:(id)sender {
  if (_threeD.state == NSControlStateValueOn) {
    [self showSceneFrom:nil];
    [_canvas turnScene];
  } else {
    _canvas.scene = _scene = nil;
  }
  [self showState];
}
// `old`: a scene of another copy, which this one is seen as
- (void)showSceneFrom:(SRLayerScene *)old {
  _scene = [[SRLayerScene alloc] initWithMirror:_mirror];
  _scene.clipsContent = _clip.state == NSControlStateValueOn;
  _scene.showsWireframes = _outlines.state == NSControlStateValueOn;
  _scene.showsPlaceholders = _standIns.state == NSControlStateValueOn;
  _scene.selectedNode = _selected;
  if (old) {
    _scene.spacing = old.spacing;
    _scene.yaw = old.yaw;
    _scene.pitch = old.pitch;
    _scene.zoom = old.zoom;
    _scene.pan = old.pan;
  }
  _spacing.doubleValue = _scene.spacing;
  _canvas.scene = _scene;
}
- (void)spacingChanged:(id)sender {
  _scene.spacing = _spacing.doubleValue;
}
- (void)clipChanged:(id)sender {
  _scene.clipsContent = _clip.state == NSControlStateValueOn;
}
- (void)outlinesChanged:(id)sender {
  _scene.showsWireframes = _outlines.state == NSControlStateValueOn;
}
- (void)standInsChanged:(id)sender {
  _mirror.showsPlaceholders = _scene.showsPlaceholders = _standIns.state == NSControlStateValueOn;
}

// ---------------------------------------------------------------- selection and edits
// From the screen the tree selects the row for it (the nearest layer above it with a row, when only views are listed), and that is
// the selection.
- (void)select:(NSNumber *)nid fromTree:(BOOL)fromTree {
  if (!fromTree) {
    nid = [_tree selectNode:nid] ?: nid;   // one that the filter hides stays selected
  }
  _selected = _canvas.selected = nid;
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

// ---------------------------------------------------------------- freezing
- (void)freezeClicked:(id)sender {
  if (_frozen) {
    [self unfreeze];
  } else if (_updatesLeft || _countdown) {
    [self disarm];
  } else if (_options.shown) {
    [_options close];
  } else {
    SRFreezeOptions *options = [SRFreezeOptions new];
    __weak SRLayersView *weakSelf = self;
    options.onFreeze = ^(SRFreezeWhen when, NSInteger count) {
      [weakSelf arm:when count:count];
    };
    _options = [NSPopover new];
    _options.contentViewController = options;
    _options.behavior = NSPopoverBehaviorTransient;
    [_options showRelativeToRect:_freeze.bounds ofView:_freeze preferredEdge:NSRectEdgeMaxY];
  }
  [self showState];
}
- (void)arm:(SRFreezeWhen)when count:(NSInteger)count {
  [_options close];
  [self disarm];
  if (when == SRFreezeNow || count < 1) {
    [self freezeNow];
  } else if (when == SRFreezeAfterUpdates) {
    _updatesLeft = count;
  } else {
    _freezeAt = [NSDate dateWithTimeIntervalSinceNow:count];
    __weak SRLayersView *weakSelf = self;
    _countdown = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) {
      SRLayersView *s = weakSelf;
      if (s->_freezeAt.timeIntervalSinceNow <= 0) {
        [s freezeNow];
      }
      [s showState];
    }];
  }
  [self showState];
}
- (void)disarm {
  [_countdown invalidate];
  _countdown = nil;
  _freezeAt = nil;
  _updatesLeft = 0;
}
// The session is given a clone to stream into, so this copy stays as it is; its animations are paused where they are.
- (void)freezeNow {
  [self disarm];
  if (!_mirror || !_token) {
    return;
  }
  [_session detachLayerMirror];
  _frozen = YES;
  _missed = 0;
  _frozenAt = [NSDate date];
  CALayer *root = _mirror.rootLayer;
  CFTimeInterval now = [root convertTime:CACurrentMediaTime() fromLayer:nil];
  root.speed = 0;
  root.timeOffset = now;
  _canvas.showsCopy = YES;
}
- (void)unfreeze {
  _frozen = NO;
  _frozenAt = nil;
  _canvas.showsCopy = NO;
  [self take:_session.layerMirror];
}

// ---------------------------------------------------------------- what it says
- (void)showState {
  SRSession *s = _session;
  BOOL live = _token && _mirror, armed = _updatesLeft || _countdown;
  _attributes.editable = live && !_frozen && s.inControl;
  _last.hidden = !_attributes.editable;
  for (NSView *v in _content) {
    v.hidden = !_mirror || (v == _last && _last.hidden);
  }
  _filled.active = _mirror != nil;
  _pick.enabled = live && !_frozen && !_scene;
  _threeD.enabled = _freeze.enabled = live;
  _switches.hidden = !_scene && !_frozen;
  _spacing.hidden = _clip.hidden = _outlines.hidden = !_scene;
  _freeze.state = _frozen || armed ? NSControlStateValueOn : NSControlStateValueOff;
  _freeze.toolTip = _frozen ? @"Back to the live layers" : armed ? @"Cancel the freeze" : @"Hold the layers as they are";
  NSString *text = _ended || !s ? @"The app has ended." : !s.takesScripts ? @"It takes no commands (SCRIPT_DISABLE), so its layers can’t be read." : s.suspended ? @"The app is suspended. Its layers show once it goes on."
                 : @"Waiting for the app…";
  if (_frozen) {
    text = [@"Frozen at " stringByAppendingString:[NSDateFormatter localizedStringFromDate:_frozenAt dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle]];
    if (_missed) {
      text = [text stringByAppendingFormat:@", %lu update%@ since", (unsigned long)_missed, _missed == 1 ? @"" : @"s"];
    }
  } else if (_updatesLeft) {
    text = [NSString stringWithFormat:@"Freezes after %ld more update%@", (long)_updatesLeft, _updatesLeft == 1 ? @"" : @"s"];
  } else if (_countdown) {
    text = [NSString stringWithFormat:@"Freezes in %.0f s", ceil(MAX(_freezeAt.timeIntervalSinceNow, 0))];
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
    for (NSNumber *nid in [_tree pathOf:_selected]) {
      [path addObject:[self nameOf:nid]];
    }
    [lines addObject:[NSString stringWithFormat:@"A person has picked this view%@: %@", _frozen ? [@", in the layers as they were at " stringByAppendingString:_frozenAt.description] : @"", [self nameOf:_selected]]];
    [lines addObject:[NSString stringWithFormat:@"Its layer in `simrun inspect`: #%@, %@", _selected, p[@"class"]]];
    if (p[@"viewController"]) {
      [lines addObject:[@"The view of: " stringByAppendingString:SRReadableClassName(p[@"viewController"])]];
    }
    [lines addObject:[@"Its place in the tree: " stringByAppendingString:[path componentsJoinedByString:@" > "]]];
    [lines addObject:[@"Its frame on the screen, in points: " stringByAppendingString:Place(r)]];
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
  void (^finish)(NSArray<NSString *> *) = ^(NSArray<NSString *> *texts) {
    if (!texts) {
      [lines addObject:@"The texts in it couldn’t be read."];
    } else if (texts.count) {
      [lines addObject:[@"Texts in it: " stringByAppendingString:[texts componentsJoinedByString:@", "]]];
    }
    [lines addObjectsFromArray:changed];
    done(lines.count ? [lines componentsJoinedByString:@"\n"] : nil);
  };
  if (CGRectIsNull(r)) {
    finish(@[]);
  } else if (!_token || _frozen || _session.suspended) {
    finish(nil);
  } else {
    [self textsIn:r then:finish];
  }
}
// What the accessibility elements there are called: the layers have only pictures of the text.
- (void)textsIn:(CGRect)r then:(void (^)(NSArray<NSString *> *texts))done {
  NSString *source = [NSString stringWithFormat:@"const [x, y, w, h] = [%f, %f, %f, %f];\n"
                                                 "return (await app.ax.elements()).filter(({ frame: f }) => { const a = f.x + f.width / 2, b = f.y + f.height / 2; return a >= x && a <= x + w && b >= y && b <= y + h; })\n"
                                                 "  .flatMap(e => [e.name, e.value]).filter(t => typeof t === 'string' && t).slice(0, 20).map(t => JSON.stringify(t.slice(0, 200)));",
                                                r.origin.x, r.origin.y, r.size.width, r.size.height];
  __block BOOL answered = NO;
  void (^answer)(NSString *) = ^(NSString *result) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (answered) {
        return;
      }
      answered = YES;
      id texts = result ? [NSJSONSerialization JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:nil] : nil;
      done([texts isKindOfClass:NSArray.class] ? texts : nil);
    });
  };
  SRScriptRun *run = [_session runScript:source flags:SR_SCRIPT_FLAG_JSON output:^(NSString *key, NSString *text) {
    if (![@[ @"log", @"warning" ] containsObject:key]) {
      answer([key isEqual:@"result"] ? text : nil);
    }
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, run ? (int64_t)(kTextsTake * NSEC_PER_SEC) : 0), dispatch_get_main_queue(), ^{
    [run cancel:nil];
    answer(nil);
  });
}
@end
