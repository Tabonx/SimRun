// data.m — see data.h.
#import "data.h"
#import "apps/appdata.h"
#import "apps/builds.h"
#import "interface/interface.h"
#import "run/question.h"
#import "session/stateview.h"
#import "device/containers.h"

static const NSUInteger kMostItems = 100;
static const NSTimeInterval kSizeLasts = 10;

static NSString *Text(id value) {
  NSString *text = [value isKindOfClass:NSData.class] ? [[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding] : [value description];
  return [text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound ? text : nil;
}
NSDictionary *SRDescribeKeychainItem(NSDictionary *item) {
  NSDictionary *a = [item[@"attributes"] isKindOfClass:NSDictionary.class] ? item[@"attributes"] : @{};
  NSString *class = item[@"class"], *key = @{ @"0": @"Public key", @"1": @"Private key", @"2": @"Symmetric key" }[[a[@"kcls"] description] ?: @""];
  BOOL password = [class isEqual:@"genp"] || [class isEqual:@"inet"];
  NSMutableArray *names = [NSMutableArray array];
  for (NSString *attribute in password ? @[ @"acct", [class isEqual:@"inet"] ? @"srvr" : @"svce" ] : @[ @"labl", @"atag" ]) {
    NSString *text = Text(a[attribute]);
    if (text.length) {
      [names addObject:text];
    }
  }
  NSMutableDictionary *d = [@{ @"kind": password ? @"Password" : [class isEqual:@"cert"] ? @"Certificate" : key ?: @"Key", @"name": [names componentsJoinedByString:@", "] } mutableCopy];
  id value = item[@"value"];
  d[@"value"] = password && [value isKindOfClass:NSString.class] ? value : nil;
  d[@"size"] = [value isKindOfClass:NSData.class] ? @([value length]) : nil;
  return d;
}

static id KeyOf(NSDictionary *item) {
  return item[@"uuid"] ?: item;
}

@implementation SRDataView {
  NSString *_identifier, *_name, *_profile;
  BOOL _enabled, _reading, _again;
  NSStackView *_stack, *_states, *_items;
  NSTextField *_profileName, *_size, *_statesHead, *_itemsHead;
  NSButton *_reveal, *_save, *_reset;
  NSDictionary *_shownFacts;   // what the rows are of
  NSMutableSet *_open;   // the items whose passwords show, see KeyOf()
  NSTimer *_timer;
  NSNumber *_bytes;
  NSDate *_measured;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) {
    return nil;
  }
  _open = [NSMutableSet set];
  __weak SRDataView *weakSelf = self;
  _profileName = SRInspectorLabel(@"", 13, NSColor.labelColor);
  _profileName.selectable = YES;
  _size = SRInspectorLabel(@"", 13, NSColor.secondaryLabelColor);
  _reveal = SRBlockButton(@"Show in Finder", ^{
    [weakSelf reveal];
  });
  _statesHead = SRInspectorHeading(@"");
  _states = [self column];
  _save = [self button:@"Save State…" change:@{ @"do": @"save" }];
  _itemsHead = SRInspectorHeading(@"");
  _items = [self column];
  _reset = [self button:@"Reset Data…" change:@{ @"do": @"reset" }];
  _stack = [self column];
  _stack.spacing = 8;
  _stack.edgeInsets = NSEdgeInsetsMake(14, SRInspectorMargin, SRInspectorMargin, SRInspectorMargin);
  _stack.translatesAutoresizingMaskIntoConstraints = NO;
  [self addSubview:_stack];
  [NSLayoutConstraint activateConstraints:@[
    [_stack.topAnchor constraintEqualToAnchor:self.topAnchor], [_stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [_stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor], [_stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
  ]];
  [self add:[self row:@[ SRInspectorLabel(@"Profile", 13, NSColor.labelColor) ] end:@[ _profileName ]] to:_stack];
  [self add:[self row:@[ SRInspectorLabel(@"Folder", 13, NSColor.labelColor) ] end:@[ _size, _reveal ]] to:_stack];
  for (NSView *v in @[ _statesHead, _states, _save, _itemsHead, _items, _reset ]) {
    if ([v isKindOfClass:NSStackView.class]) {
      [self add:v to:_stack];
    } else {
      [_stack addArrangedSubview:v];
    }
  }
  for (NSView *v in @[ _stack.arrangedSubviews[1], _save, _items ]) {
    [_stack setCustomSpacing:18 afterView:v];
  }
  return self;
}
- (void)dealloc {
  [_timer invalidate];
}

// ---------------------------------------------------------------- its parts
- (NSStackView *)column {
  NSStackView *column = [NSStackView new];
  column.orientation = NSUserInterfaceLayoutOrientationVertical;
  column.alignment = NSLayoutAttributeLeading;
  column.spacing = 4;
  return column;
}
- (void)add:(NSView *)view to:(NSStackView *)column {
  [column addArrangedSubview:view];
  [view.widthAnchor constraintEqualToAnchor:column.widthAnchor constant:-column.edgeInsets.left - column.edgeInsets.right].active = YES;
}
- (NSStackView *)row:(NSArray<NSView *> *)views end:(NSArray<NSView *> *)end {
  NSStackView *row = [NSStackView new];
  for (NSView *v in views) {
    [row addView:v inGravity:NSStackViewGravityLeading];
  }
  for (NSView *v in end) {
    [row addView:v inGravity:NSStackViewGravityTrailing];
  }
  return row;
}
- (NSButton *)button:(NSString *)title change:(NSDictionary *)change {
  __weak SRDataView *weakSelf = self;
  return SRBlockButton(title, ^{
    weakSelf.onChange(change);
  });
}
- (NSPopUpButton *)menu:(NSString *)title of:(NSString *)what items:(NSArray<NSArray *> *)items {   // [title, block, may]
  NSPopUpButton *menu = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
  menu.autoenablesItems = NO;
  [menu addItemWithTitle:title];
  for (NSArray *one in items) {
    NSMenuItem *item = [menu.menu addItemWithTitle:one[0] action:@selector(chose:) keyEquivalent:@""];
    item.target = self;
    item.representedObject = one[1];
    item.enabled = [one[2] boolValue];
  }
  menu.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", title, what];
  [menu setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  return menu;
}
- (void)chose:(NSMenuItem *)item {
  ((dispatch_block_t)item.representedObject)();
}
- (void)reveal {
  NSString *path = [SREnvironment containerPathForIdentifier:_identifier profile:_profile];
  [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:path] ]];
}

// ---------------------------------------------------------------- what is there
- (void)show:(NSString *)identifier name:(NSString *)name profile:(NSString *)profile enabled:(BOOL)enabled {
  BOOL same = [identifier isEqual:_identifier] && (profile == _profile || [profile isEqual:_profile]) && [name isEqual:_name];
  if (same && enabled == _enabled) {
    return;
  }
  _identifier = identifier;
  _name = name;
  _profile = [SREnvironment normalizedProfile:profile];
  _enabled = enabled;
  _save.enabled = _reset.enabled = enabled;
  _profileName.stringValue = SRShownProfile(profile);
  _statesHead.stringValue = [@"Saved states of " stringByAppendingString:name];
  _itemsHead.stringValue = _profile ? @"Keychain, only this profile" : @"Keychain, shared with other apps in Default";
  _shownFacts = nil;
  if (!same) {
    [_open removeAllObjects];
    _measured = nil;
    _bytes = nil;
  }
  [self refresh];
}
- (void)setShown:(BOOL)shown {
  [super setShown:shown];
  [_timer invalidate];
  _timer = nil;
  if (!shown) {
    if (_open.count) {
      [_open removeAllObjects];
      _shownFacts = nil;
    }
    return;
  }
  __weak SRDataView *weakSelf = self;
  _timer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t) {
    SRDataView *s = weakSelf;
    if (s && !s->_reading) {
      [s refresh];
    }
  }];
  [self refresh];
}
- (void)refresh {
  _again = _reading;
  if (_reading || !self.shown || !_identifier) {
    return;
  }
  _reading = YES;
  NSString *identifier = _identifier, *profile = _profile;
  NSNumber *bytes = _measured && -_measured.timeIntervalSinceNow < kSizeLasts ? _bytes : nil;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *container = [SREnvironment containerPathForIdentifier:identifier profile:profile];
    NSMutableDictionary *facts = [@{ @"states": SRSavedStates(identifier) } mutableCopy];
    facts[@"items"] = SRKeychainItemsOf(identifier, profile);
    NSNumber *size = bytes ?: [NSFileManager.defaultManager fileExistsAtPath:container] ? @(SRSizeOf(container)) : @-1;
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_reading = NO;
      BOOL same = [identifier isEqual:self->_identifier] && (profile == self->_profile || [profile isEqual:self->_profile]);
      if (self->_again || !same) {
        [self refresh];
      }
      if (!same) {
        return;
      }
      if (!bytes) {
        self->_bytes = size;
        self->_measured = [NSDate date];
      }
      self->_size.stringValue = size.longLongValue < 0 ? @"none" : [NSByteCountFormatter stringFromByteCount:size.longLongValue countStyle:NSByteCountFormatterCountStyleFile];
      self->_reveal.enabled = size.longLongValue >= 0;
      facts[@"open"] = [self->_open copy];
      [self showFacts:facts];
    });
  });
}
- (void)showFacts:(NSDictionary *)facts {
  if ([facts isEqual:_shownFacts] || [NSRunLoop.mainRunLoop.currentMode isEqual:NSEventTrackingRunLoopMode]) {   // a menu of a row is open
    return;
  }
  _shownFacts = facts;
  for (NSStackView *column in @[ _states, _items ]) {
    for (NSView *v in column.arrangedSubviews.copy) {
      [v removeFromSuperview];
    }
  }
  for (NSDictionary *state in facts[@"states"]) {
    [self add:[self rowOfState:state] to:_states];
  }
  if (![facts[@"states"] count]) {
    [self add:SRInspectorNote(@"None yet. A state keeps the data as it is now, to go back to.") to:_states];
  }
  NSArray<NSDictionary *> *items = facts[@"items"];
  for (NSDictionary *item in [items subarrayWithRange:NSMakeRange(0, MIN(items.count, kMostItems))]) {
    [self add:[self rowOfItem:item] to:_items];
  }
  if (!items.count) {
    [self add:SRInspectorNote(items ? @"No items." : @"The keychain file can’t be read, and apps get an error from it.") to:_items];
  } else if (items.count > kMostItems) {
    [self add:SRInspectorNote([NSString stringWithFormat:@"%lu more", (unsigned long)(items.count - kMostItems)]) to:_items];
  }
  [(SRInspector *)self.window place];
}
- (NSView *)rowOfState:(NSDictionary *)state {
  __weak SRDataView *weakSelf = self;
  NSArray *(^item)(NSString *, NSString *) = ^(NSString *title, NSString *what) {
    return @[ title, ^{
      weakSelf.onChange(@{ @"do": what, @"state": state[@"name"] });
    }, @(self->_enabled) ];
  };
  NSTextField *name = SRInspectorLabel(state[@"name"], 13, NSColor.labelColor);
  NSString *from = [NSString stringWithFormat:@"from %@, %@", SRShownProfile(state[@"profile"]), SRDescribeDate(state[@"savedAt"])];
  NSTextField *source = SRInspectorLabel(from, 11, NSColor.secondaryLabelColor);
  name.toolTip = name.stringValue;
  source.toolTip = from;
  NSStackView *both = [self column];
  both.spacing = 0;
  for (NSTextField *text in @[ name, source ]) {
    [text setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [both addArrangedSubview:text];
  }
  return [self row:@[ both ] end:@[ [self menu:@"Restore" of:state[@"name"] items:@[ item(@"Restore…", @"restore"), item(@"Delete State…", @"delete") ]] ]];
}
- (NSView *)rowOfItem:(NSDictionary *)item {
  __weak SRDataView *weakSelf = self;
  NSDictionary *d = SRDescribeKeychainItem(item);
  NSString *value = d[@"value"];
  BOOL open = value && [_open containsObject:KeyOf(item)];
  NSTextField *name = SRInspectorLabel([d[@"name"] length] ? d[@"name"] : @"no name", 13, NSColor.labelColor);
  name.toolTip = name.stringValue;
  NSTextField *second = SRInspectorLabel([NSString stringWithFormat:@"%@  %@", d[@"kind"], open ? value : value ? @"•••••" : d[@"size"] ? [NSString stringWithFormat:@"%@ bytes", d[@"size"]] : @""],
                                         11, NSColor.secondaryLabelColor);
  second.selectable = open;
  NSStackView *both = [self column];
  both.spacing = 0;
  for (NSTextField *text in @[ name, second ]) {
    [text setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [both addArrangedSubview:text];
  }
  NSMutableArray *items = [NSMutableArray array];
  if (value) {
    [items addObject:@[ open ? @"Hide Password" : @"Show Password", ^{
      [weakSelf toggle:KeyOf(item)];
    }, @YES ]];
    [items addObject:@[ @"Copy Password", ^{
      NSPasteboard *board = NSPasteboard.generalPasteboard;
      [board clearContents];
      [board setString:value forType:NSPasteboardTypeString];
      [board setString:@"" forType:@"org.nspasteboard.ConcealedType"];   // clipboard histories leave it out: http://nspasteboard.org
    }, @YES ]];
  }
  [items addObject:@[ @"Delete Item…", ^{
    weakSelf.onChange(@{ @"do": @"forget", @"item": item });
  }, @(_enabled) ]];
  NSPopUpButton *menu = [self menu:@"" of:name.stringValue items:items];
  menu.itemArray[0].image = [NSImage imageWithSystemSymbolName:@"ellipsis" accessibilityDescription:nil];
  menu.bordered = NO;
  ((NSPopUpButtonCell *)menu.cell).arrowPosition = NSPopUpNoArrow;
  menu.accessibilityLabel = [@"More for " stringByAppendingString:name.stringValue];
  return [self row:@[ both ] end:@[ menu ]];
}
- (void)toggle:(id)key {
  if ([_open containsObject:key]) {
    [_open removeObject:key];
  } else {
    [_open addObject:key];
  }
  [self refresh];
}
@end
