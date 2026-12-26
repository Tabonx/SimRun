// conditions.m — see conditions.h.
#import "conditions.h"
#import "conditionrows.h"
#import "session/stateview.h"

static const CGFloat kMargin = 20, kRow = 28;

static NSTextField *Label(NSString *text, CGFloat size, NSColor *color) {
  NSTextField *l = [NSTextField labelWithString:text];
  l.font = [NSFont systemFontOfSize:size];
  l.textColor = color;
  l.lineBreakMode = NSLineBreakByTruncatingTail;
  return l;
}

// ---------------------------------------------------------------- a row
@interface SRConditionRow : NSView
@property (copy) void (^onChange)(NSDictionary *change);
- (instancetype)initWithName:(NSString *)name;
- (void)show:(NSDictionary *)row enabled:(BOOL)enabled;
@end

@implementation SRConditionRow {
  NSDictionary *_row;
  BOOL _enabled;
  NSImageView *_dot;
  NSButton *_reset, *_relaunch;
  NSControl *_control;
  NSTextField *_value, *_note;
  NSStackView *_below;
  NSLayoutConstraint *_room;   // for what is below
}
- (instancetype)initWithName:(NSString *)name {
  if (!(self = [super initWithFrame:NSZeroRect])) {
    return nil;
  }
  __weak SRConditionRow *weakSelf = self;
  _dot = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:@"Changed"]];
  _dot.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:7 weight:NSFontWeightRegular];
  _dot.contentTintColor = NSColor.controlAccentColor;
  _reset = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.counterclockwise" accessibilityDescription:[@"Reset " stringByAppendingString:name]]
                              target:self action:@selector(reset:)];
  _reset.bordered = NO;
  _reset.toolTip = [@"Reset " stringByAppendingString:name];
  if ([name isEqualToString:SRAppearanceRow]) {
    _control = [NSSegmentedControl segmentedControlWithLabels:@[ @"Light", @"Dark" ] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(chose:)];
  } else if ([name isEqualToString:SRTextSizeRow]) {
    NSSlider *slider = [NSSlider sliderWithValue:0 minValue:0 maxValue:1 target:self action:@selector(chose:)];
    slider.allowsTickMarkValuesOnly = YES;
    slider.continuous = NO;
    [slider.widthAnchor constraintEqualToConstant:100].active = YES;
    _control = slider;
    _value = Label(@"", 12, NSColor.secondaryLabelColor);
  } else {
    NSPopUpButton *menu = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
    menu.autoenablesItems = NO;
    _control = menu;
  }
  _control.accessibilityLabel = name;
  _note = Label(@"", 11, NSColor.secondaryLabelColor);
  _relaunch = SRBlockButton(@"Relaunch Now", ^{
    weakSelf.onChange(@{ @"do": @"relaunch" });
  });
  _relaunch.controlSize = NSControlSizeSmall;
  _relaunch.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
  NSStackView *right = [NSStackView stackViewWithViews:_value ? @[ _control, _value ] : @[ _control ]];
  _below = [NSStackView stackViewWithViews:@[ _note, _relaunch ]];
  NSTextField *title = Label(name, 13, NSColor.labelColor);
  [title setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  [_control setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  for (NSView *v in @[ _dot, title, _reset, right, _below ]) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:v];
  }
  NSLayoutYAxisAnchor *middle = title.centerYAnchor;
  _room = [self.bottomAnchor constraintGreaterThanOrEqualToAnchor:_below.bottomAnchor constant:4];
  NSLayoutConstraint *close = [self.bottomAnchor constraintEqualToAnchor:self.topAnchor constant:kRow];
  close.priority = NSLayoutPriorityDefaultLow;
  [NSLayoutConstraint activateConstraints:@[
    [middle constraintEqualToAnchor:self.topAnchor constant:kRow / 2], close, [self.bottomAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor constant:kRow],
    [_dot.centerXAnchor constraintEqualToAnchor:self.leadingAnchor constant:kMargin / 2], [_dot.centerYAnchor constraintEqualToAnchor:middle],
    [title.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:kMargin],
    [_reset.leadingAnchor constraintEqualToAnchor:title.trailingAnchor constant:6], [_reset.centerYAnchor constraintEqualToAnchor:middle],
    [right.leadingAnchor constraintGreaterThanOrEqualToAnchor:_reset.trailingAnchor constant:8], [right.centerYAnchor constraintEqualToAnchor:middle],
    [right.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-kMargin],
    [_below.topAnchor constraintEqualToAnchor:self.topAnchor constant:kRow], [_below.trailingAnchor constraintEqualToAnchor:right.trailingAnchor],
    [_below.leadingAnchor constraintGreaterThanOrEqualToAnchor:title.leadingAnchor],
  ]];
  return self;
}
- (void)reset:(id)sender {
  self.onChange(_row[@"reset"]);
}
- (void)chose:(id)sender {
  id change = [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject]
            : [_row[@"choices"] objectAtIndex:[_control isKindOfClass:NSSlider.class] ? (NSUInteger)_control.integerValue : (NSUInteger)[(NSSegmentedControl *)_control selectedSegment]][@"change"];
  self.onChange(change);
}

- (NSMenu *)menuOf:(NSArray<NSDictionary *> *)choices {
  NSMenu *menu = [NSMenu new];
  menu.autoenablesItems = NO;
  for (NSDictionary *choice in choices) {
    if (!choice[@"title"]) {
      [menu addItem:NSMenuItem.separatorItem];
      continue;
    }
    NSMenuItem *item = [menu addItemWithTitle:choice[@"title"] action:choice[@"change"] ? @selector(chose:) : nil keyEquivalent:@""];
    item.target = self;
    item.representedObject = choice[@"change"];
    item.state = [choice[@"on"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    item.submenu = choice[@"choices"] ? [self menuOf:choice[@"choices"]] : nil;
    item.enabled = choice[@"choices"] || (choice[@"change"] && _enabled);
  }
  return menu;
}
- (void)show:(NSDictionary *)row enabled:(BOOL)enabled {
  if ([_row isEqual:row] && _enabled == enabled) {   // an open menu or a slider in a hand stays as it is
    if (![NSRunLoop.mainRunLoop.currentMode isEqual:NSEventTrackingRunLoopMode]) {
      [self showValue];
    }
    return;
  }
  _row = row;
  _enabled = enabled;
  _dot.hidden = ![row[@"changed"] boolValue];
  _reset.hidden = _dot.hidden || !enabled || !row[@"reset"];
  _note.stringValue = row[@"note"] ?: @"";
  _relaunch.hidden = ![row[@"relaunch"] boolValue] || !enabled;
  _below.hidden = !row[@"note"];
  _room.active = !_below.hidden;
  _value.stringValue = row[@"value"];
  NSArray<NSDictionary *> *choices = row[@"choices"];
  if ([_control isKindOfClass:NSSegmentedControl.class]) {
    _control.enabled = enabled;
  } else if ([_control isKindOfClass:NSSlider.class]) {
    NSSlider *slider = (NSSlider *)_control;
    slider.maxValue = choices.count - 1;
    slider.numberOfTickMarks = (NSInteger)choices.count;
    slider.accessibilityValueDescription = row[@"value"];
    slider.enabled = enabled;
  } else {
    NSMenu *menu = [self menuOf:choices];
    [menu insertItemWithTitle:row[@"value"] action:nil keyEquivalent:@"" atIndex:0];   // what the button shows
    ((NSPopUpButton *)_control).menu = menu;
    _control.enabled = choices.count > 0;   // also to look at what is in it
  }
  [self showValue];
}
- (void)showValue {   // a click has moved the control before the app has taken anything
  if ([_control isKindOfClass:NSSegmentedControl.class]) {
    ((NSSegmentedControl *)_control).selectedSegment = [_row[@"choices"][1][@"on"] boolValue] ? 1 : 0;
  } else if ([_control isKindOfClass:NSSlider.class]) {
    _control.integerValue = [_row[@"index"] integerValue];
  }
}
@end

// ---------------------------------------------------------------- the tab
@implementation SRConditionsView {
  NSStackView *_stack, *_banner;
  NSTextField *_why, *_count;
  NSButton *_takeOver, *_move, *_lock, *_resetRun;
  NSArray<NSButton *> *_actions;
  NSMutableDictionary<NSString *, SRConditionRow *> *_rows;
  NSMutableDictionary<NSString *, NSStackView *> *_sections;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _rows = [NSMutableDictionary dictionary];
  _sections = [NSMutableDictionary dictionary];
  _stack = [NSStackView new];
  _stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  _stack.alignment = NSLayoutAttributeLeading;
  _stack.spacing = 14;
  _stack.edgeInsets = NSEdgeInsetsMake(16, 0, kMargin, 0);
  _stack.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:_stack];
  [NSLayoutConstraint activateConstraints:@[
    [_stack.topAnchor constraintEqualToAnchor:self.topAnchor], [_stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    [_stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor], [_stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
  ]];
  NSTextField *title = Label(@"Conditions", 15, NSColor.labelColor);
  title.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
  [self add:@[ title ]];
  _why = [NSTextField wrappingLabelWithString:@""];
  _why.textColor = NSColor.secondaryLabelColor;
  _why.selectable = NO;
  [_why setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  _takeOver = [self button:@"Take Over" change:@{ @"do": @"takeover" }];
  _banner = [self add:@[ _why, _takeOver ]];
  for (NSString *section in @[ @"Look", @"World" ]) {
    NSStackView *rows = [NSStackView new];
    rows.orientation = NSUserInterfaceLayoutOrientationVertical;
    rows.alignment = NSLayoutAttributeLeading;
    rows.spacing = 0;
    [rows addArrangedSubview:[self headed:section]];
    [self fill:rows in:_stack];
    _sections[section] = rows;
  }
  _move = [self button:@"" change:nil];
  _move.target = self;
  _move.action = @selector(move:);
  _lock = [self button:@"" change:nil];
  _lock.target = self;
  _lock.action = @selector(lock:);
  NSButton *memory = [self button:@"Memory Warning" change:@{ @"perform": @"memory-warning", @"args": @{} }];
  NSButton *url = [self button:@"Open URL…" change:@{ @"ask": @"url" }], *push = [self button:@"Send Push…" change:@{ @"ask": @"push" }];
  _actions = @[ _move, _lock, memory, url, push ];
  NSStackView *act = [NSStackView stackViewWithViews:@[ [self headed:@"Do"], [self line:@[ _move, _lock ]], [self line:@[ memory, url ]], [self line:@[ push ]] ]];
  act.orientation = NSUserInterfaceLayoutOrientationVertical;
  act.alignment = NSLayoutAttributeLeading;
  act.spacing = 8;
  [self fill:act in:_stack];
  _count = Label(@"", 12, NSColor.secondaryLabelColor);
  _count.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
  [_count setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  _resetRun = [self button:@"Reset Run" change:@{ @"do": @"reset" }];
  _resetRun.toolTip = @"Puts back what belongs to this run, not its location and permissions, which others share";
  NSStackView *foot = [self add:@[ _count, [self button:@"Copy for Agent" change:@{ @"do": @"copy" }], _resetRun ]];
  [_stack setCustomSpacing:20 afterView:_stack.arrangedSubviews[_stack.arrangedSubviews.count - 2]];
  foot.spacing = 8;
  return self;
}

- (void)fill:(NSView *)view in:(NSStackView *)stack {
  [stack addArrangedSubview:view];
  [view.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
}
- (NSStackView *)line:(NSArray<NSView *> *)views {
  NSStackView *line = [NSStackView stackViewWithViews:views];
  line.edgeInsets = NSEdgeInsetsMake(0, kMargin, 0, kMargin);
  return line;
}
- (NSStackView *)add:(NSArray<NSView *> *)views {
  NSStackView *line = [self line:views];
  [self fill:line in:_stack];
  return line;
}
- (NSView *)headed:(NSString *)section {
  NSTextField *head = Label(section, 11, NSColor.secondaryLabelColor);
  head.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
  return [self line:@[ head ]];
}
- (NSButton *)button:(NSString *)title change:(NSDictionary *)change {
  __weak SRConditionsView *weakSelf = self;
  return SRBlockButton(title, ^{
    [weakSelf wants:change];
  });
}
- (void)wants:(NSDictionary *)change {
  if (change && self.onChange) {
    self.onChange(change);
  }
}
- (void)move:(NSButton *)sender {
  [self wants:@{ @"perform": sender.tag ? @"foreground" : @"background", @"args": @{} }];
}
- (void)lock:(NSButton *)sender {
  [self wants:@{ @"perform": sender.tag ? @"foreground" : @"lock", @"args": @{} }];
}

- (void)show:(NSDictionary *)conditions languages:(NSArray<NSString *> *)languages why:(NSString *)why looking:(BOOL)looking {
  __weak SRConditionsView *weakSelf = self;
  NSArray<NSDictionary *> *rows = SRConditionRows(conditions, languages);
  NSUInteger changed = 0, own = 0;
  for (NSDictionary *row in rows) {
    SRConditionRow *view = _rows[row[@"name"]];
    if (!view) {
      view = [[SRConditionRow alloc] initWithName:row[@"name"]];
      view.onChange = ^(NSDictionary *change) {
        [weakSelf wants:change];
      };
      [self fill:view in:_sections[row[@"section"]]];
      _rows[row[@"name"]] = view;
    }
    [view show:row enabled:!why];
    changed += [row[@"changed"] boolValue];
    own += [row[@"changed"] boolValue] && row[@"reset"] && !row[@"reset"][@"perform"];
  }
  for (NSString *name in _rows) {
    _rows[name].hidden = ![[rows valueForKey:@"name"] containsObject:name];
  }
  _sections[@"Look"].hidden = !conditions[@"settings"];
  BOOL locked = [conditions[@"state"] isEqual:@"locked"], away = [conditions[@"state"] isEqual:@"background"];
  _move.tag = away;
  _move.title = away ? @"Bring to Front" : @"Go to Background";
  _lock.tag = locked;
  _lock.title = locked ? @"Unlock" : @"Lock";
  for (NSButton *b in _actions) {
    b.enabled = !why && !(b == _move && locked);
  }
  _why.stringValue = why ?: @"";
  _takeOver.hidden = !looking;
  _banner.hidden = !why;
  _count.stringValue = changed ? [NSString stringWithFormat:@"%lu changed", (unsigned long)changed] : @"";
  _resetRun.enabled = !why && own;
}
@end
