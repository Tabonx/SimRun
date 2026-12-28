// apppage.m — see apppage.h.
#import "apppage.h"
#import "apps/appdata.h"
#import "interface/interface.h"
#import "run/run.h"
#import "running/running.h"

static const NSUInteger kMost = 6;
static const NSTimeInterval kReadEvery = 5, kMeasureEvery = 30;

@implementation SRPageRow
- (BOOL)isEqual:(SRPageRow *)other {   // the same line, whatever it says now
  return [other isKindOfClass:SRPageRow.class] && [_identifier isEqual:other.identifier];
}
- (NSUInteger)hash {
  return _identifier.hash;
}
@end

@implementation SRPageLine {
  NSTextField *_title, *_detail, *_more;
  NSButton *_button, *_menu;
  NSLayoutConstraint *_beforeMore;
  SRPageRow *_row;
}
static NSTextField *Text(NSColor *color) {
  NSTextField *l = [NSTextField labelWithString:@""];
  l.textColor = color;
  l.lineBreakMode = NSLineBreakByTruncatingMiddle;
  [l setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  return l;
}
- (void)loadView {
  _title = Text(NSColor.labelColor);
  _detail = Text(NSColor.secondaryLabelColor);
  _more = Text(NSColor.secondaryLabelColor);
  _detail.lineBreakMode = NSLineBreakByTruncatingTail;
  _beforeMore = [_detail.trailingAnchor constraintLessThanOrEqualToAnchor:_more.leadingAnchor constant:-12];
  _button = [NSButton buttonWithTitle:@"" target:self action:@selector(press:)];
  _menu = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"ellipsis" accessibilityDescription:nil] target:self action:@selector(openMenu:)];
  _menu.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightRegular];
  _menu.bordered = NO;
  _menu.imageScaling = NSImageScaleNone;
  NSBox *line = [NSBox new];
  line.boxType = NSBoxSeparator;
  NSView *view = [NSView new];
  for (NSView *v in @[ _title, _detail, _more, _button, _menu, line ]) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:v];
  }
  for (NSView *v in @[ _title, _detail, _more, _button, _menu ]) {
    [v.centerYAnchor constraintEqualToAnchor:view.centerYAnchor].active = YES;
  }
  NSLayoutConstraint * (^at)(NSView *, CGFloat) = ^(NSView *v, CGFloat share) {
    return [NSLayoutConstraint constraintWithItem:v attribute:NSLayoutAttributeLeading relatedBy:NSLayoutRelationEqual toItem:view attribute:NSLayoutAttributeTrailing multiplier:share constant:0];
  };
  [NSLayoutConstraint activateConstraints:@[
    [_title.leadingAnchor constraintEqualToAnchor:view.leadingAnchor], [_title.trailingAnchor constraintLessThanOrEqualToAnchor:_detail.leadingAnchor constant:-12],
    at(_detail, 0.42), [_detail.trailingAnchor constraintLessThanOrEqualToAnchor:_button.leadingAnchor constant:-12],
    at(_more, 0.7), [_more.trailingAnchor constraintLessThanOrEqualToAnchor:_button.leadingAnchor constant:-12],
    [_button.trailingAnchor constraintEqualToAnchor:view.trailingAnchor], [_menu.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
    [_menu.widthAnchor constraintEqualToConstant:28],
    [line.leadingAnchor constraintEqualToAnchor:view.leadingAnchor], [line.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
    [line.bottomAnchor constraintEqualToAnchor:view.bottomAnchor],
  ]];
  self.view = view;
}
- (void)show:(SRPageRow *)row {
  _row = row;
  _title.stringValue = _title.toolTip = row.title ?: @"";
  _detail.stringValue = row.detail ?: @"";
  _more.stringValue = row.more ?: @"";
  _beforeMore.active = row.more != nil;
  _button.hidden = !row.button;
  _button.title = row.button ?: @"";
  _button.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", _button.title, _title.stringValue];
  _menu.hidden = row.button || !row.menu;
  _menu.accessibilityLabel = [@"Actions for " stringByAppendingString:_title.stringValue];
  self.view.menu = row.menu ? row.menu() : nil;
}
- (void)press:(id)sender {
  _row.press();
}
- (void)openMenu:(NSButton *)sender {
  [_row.menu() popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMaxY(sender.bounds) + 4) inView:sender];
}
@end

@interface SRBlockItem : NSMenuItem
@end
@implementation SRBlockItem {
  dispatch_block_t _block;
}
+ (instancetype)itemWithTitle:(NSString *)title block:(dispatch_block_t)block {
  SRBlockItem *item = [[self alloc] initWithTitle:title action:@selector(choose:) keyEquivalent:@""];
  item.target = item;
  item->_block = [block copy];
  return item;
}
- (void)choose:(id)sender {
  _block();
}
@end
static NSMenu * (^Menu(NSArray *what))(void) {   // titles and blocks in turn
  return ^{
    NSMenu *menu = [NSMenu new];
    for (NSUInteger i = 0; i < what.count; i += 2) {
      [menu addItem:[SRBlockItem itemWithTitle:what[i] block:what[i + 1]]];
    }
    return menu;
  };
}

NSString *SRWhyNotDeleted(NSDictionary *request, NSDictionary *reply) {
  NSString *state = request[@"name"];
  if (state ? [reply[@"name"] isEqual:state] : [reply[@"deleted"] containsObject:[request[@"delete"] firstObject]]) {
    return nil;
  }
  return reply[@"error"] ?: ([reply[@"running"] count] ? @"A run is using it. Quit that run first." : @"SimRun didn’t delete it.");
}

@implementation SRAppPage {
  NSWindow *_window;
  SRApp *_app;
  NSArray<NSDictionary *> *_profiles, *_states;              // { name, size, used, agent }; as SRSavedStates describes them
  NSMutableDictionary<NSString *, NSArray *> *_sizes;        // by container: { when it was measured, bytes }
  NSString *_device;
  BOOL _canWatch, _reading;
  NSDate *_read;
  NSMutableSet<NSString *> *_expanded;
}
- (instancetype)initWithWindow:(NSWindow *)window {
  if ((self = [super init])) {
    _window = window;
    _sizes = [NSMutableDictionary dictionary];
    _expanded = [NSMutableSet set];
  }
  return self;
}
- (void)show:(SRApp *)app {
  if (![_app.identifier isEqual:app.identifier]) {
    _profiles = _states = nil;
    _device = nil;
    _read = nil;
    [_expanded removeAllObjects];
  }
  _app = app;
  [self read];
  [self build];
}
- (void)read {
  if (_reading || (_read && -_read.timeIntervalSinceNow < kReadEvery)) {
    return;
  }
  _reading = YES;
  SRApp *app = _app;
  NSDictionary *sizes = [_sizes copy];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSMutableArray *profiles = [NSMutableArray array];
    NSMutableDictionary *measured = [NSMutableDictionary dictionary];
    for (NSString *name in [SREnvironment profilesForIdentifier:app.identifier]) {
      NSString *container = [SREnvironment containerPathForIdentifier:app.identifier profile:name];
      NSDate *used = [NSFileManager.defaultManager attributesOfItemAtPath:container error:nil].fileModificationDate ?: NSDate.distantPast;
      NSArray *size = sizes[container];
      if (!size || -[size[0] timeIntervalSinceNow] > kMeasureEvery) {
        size = @[ [NSDate date], @(SRSizeOf(container)) ];
      }
      measured[container] = size;
      [profiles addObject:@{@"name" : name, @"used" : used, @"size" : size[1], @"agent" : @(SRIsDisposable(container))}];
    }
    [profiles sortUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"used" ascending:NO] ]];
    NSUInteger own = [[profiles valueForKey:@"name"] indexOfObject:@"default"];
    if (own != NSNotFound) {
      NSDictionary *first = profiles[own];
      [profiles removeObjectAtIndex:own];
      [profiles insertObject:first atIndex:0];
    }
    NSArray *states = SRSavedStates(app.identifier);
    BOOL canWatch = [SREnvironment defaultRuntimeForPlatform:SRPlatformWatchOS] != nil;
    SRRunOptions *options = [SRRunOptions optionsFor:app.identifier profile:nil];
    SRRuntime *runtime = options.runtime ? [SREnvironment installedRuntimeWithBuild:options.runtime] : [SREnvironment defaultRuntimeForPlatform:app.builds.firstObject.app.platform ?: SRPlatformIOS];
    SRDeviceType *device = options.device ? [SREnvironment deviceTypeWithIdentifier:options.device runtime:runtime] : [SREnvironment defaultDeviceTypeForRuntime:runtime];
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_reading = NO;
      if (![self->_app.identifier isEqual:app.identifier]) {
        [self read];
        return;
      }
      self->_read = [NSDate date];
      [self->_sizes addEntriesFromDictionary:measured];
      BOOL news = ![profiles isEqual:self->_profiles] || ![states isEqual:self->_states] || canWatch != self->_canWatch || (device.name != self->_device && ![device.name isEqual:self->_device]);
      self->_profiles = profiles;
      self->_states = states;
      self->_canWatch = canWatch;
      self->_device = device.name;
      if (news) {
        self.onChange();
      }
    });
  });
}
- (void)readAgain {
  _read = nil;
  self.onChange();
}

- (NSArray<SRPageRow *> *)most:(NSArray<SRPageRow *> *)rows of:(NSString *)section {
  if (rows.count <= kMost + 1 || [_expanded containsObject:section]) {
    return rows;
  }
  SRPageRow *more = [SRPageRow new];
  more.identifier = [section stringByAppendingString:@"/more"];
  more.button = [NSString stringWithFormat:@"Show %lu More", (unsigned long)(rows.count - kMost)];
  __weak SRAppPage *me = self;
  more.press = ^{
    SRAppPage *page = me;
    [page->_expanded addObject:section];
    page.onChange();
  };
  return [[rows subarrayWithRange:NSMakeRange(0, kMost)] arrayByAddingObject:more];
}
- (void)build {
  NSMutableArray *builds = [NSMutableArray array], *profiles = [NSMutableArray array], *states = [NSMutableArray array], *watch = [NSMutableArray array];
  SRBuild *newest = _app.builds.firstObject;
  __weak SRAppPage *me = self;
  for (SRBuild *b in _app.builds) {
    SRPageRow *row = [SRPageRow new];
    row.identifier = b.path;
    row.title = b.place;
    row.detail = SRDescribeDate(b.built);
    row.more = b.configuration;
    row.button = @"Run";
    row.press = ^{
      [[SRRun runOf:b] start];
    };
    row.menu = Menu(@[ @"Run", row.press, @"Run With…", ^{ [SRInterface.shared runWith:[SRRun runOf:b]]; },
                       @"Show in Finder", ^{ [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:b.path] ]]; } ]);
    [builds addObject:row];
  }
  for (NSDictionary *profile in _profiles) {
    NSString *name = profile[@"name"], *own = [SREnvironment normalizedProfile:name];
    SRPageRow *row = [SRPageRow new];
    row.identifier = [@"profile/" stringByAppendingString:name];
    row.title = own ?: @"Default";
    row.detail = [NSString stringWithFormat:@"%@, %@", SRDescribeMemory([profile[@"size"] unsignedLongLongValue]), [profile[@"agent"] boolValue] ? @"by an agent" : [@"used " stringByAppendingString:SRDescribeDate(profile[@"used"])]];
    NSMutableArray *menu = [NSMutableArray array];
    if (newest) {
      SRRun * (^run)(void) = ^{
        SRRun *r = [SRRun runOf:newest];
        r.profile = own;
        return r;
      };
      [menu addObjectsFromArray:@[ @"Run in This Profile", ^{ [run() start]; }, @"Run With…", ^{ [SRInterface.shared runWith:run()]; } ]];
    }
    NSString *app = _app.identifier;
    [menu addObjectsFromArray:@[ @"Show in Finder", ^{ [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:[SREnvironment containerPathForIdentifier:app profile:own]]]; } ]];
    [menu addObjectsFromArray:@[ own ? @"Delete…" : @"Delete Data…", ^{ [me deleteProfile:own]; } ]];
    row.menu = Menu(menu);
    [profiles addObject:row];
  }
  for (NSDictionary *state in _states) {
    NSString *name = state[@"name"];
    SRPageRow *row = [SRPageRow new];
    row.identifier = [@"state/" stringByAppendingString:name];
    row.title = name;
    row.detail = [NSString stringWithFormat:@"from %@, %@", [SREnvironment normalizedProfile:state[@"profile"]] ?: @"Default", SRDescribeDate(state[@"savedAt"])];
    NSMutableArray *menu = [NSMutableArray array];
    if (newest) {
      [menu addObjectsFromArray:@[ @"Run With This State…", ^{
        SRRun *run = [SRRun runOf:newest];
        run.state = name;
        [SRInterface.shared runWith:run];
      } ]];
    }
    [menu addObjectsFromArray:@[ @"Delete…", ^{ [me deleteState:name]; } ]];
    row.menu = Menu(menu);
    [states addObject:row];
  }
  for (SRAppInfo *app in newest.app.watchApps) {
    SRPageRow *row = [SRPageRow new];
    row.identifier = [@"watch/" stringByAppendingString:app.path];
    row.title = app.name;
    row.detail = _canWatch ? @"Can run with it, from Run With…" : @"Needs a watchOS Simulator runtime";
    row.button = _canWatch ? @"Run With…" : @"Open Xcode";
    row.press = _canWatch ? ^{ [SRInterface.shared runWith:[SRRun runOf:newest]]; } : ^{ [SRInterface.shared openXcode:nil]; };
    [watch addObject:row];
  }
  _sentence = newest ? [NSString stringWithFormat:@"Run starts the newest build, in Default%@.", _device ? [@", on " stringByAppendingString:_device] : @""] : @"No build of it is on this Mac any more.";
  NSMutableArray *sections = [NSMutableArray array];
  NSMutableDictionary *rows = [NSMutableDictionary dictionary];
  NSArray *all = @[ @"Builds", builds, @"Profiles", profiles, @"Saved States", states, @"Watch App", _states ? watch : @[] ];
  for (NSUInteger i = 0; i < all.count; i += 2) {
    if ([all[i + 1] count]) {
      [sections addObject:all[i]];
      rows[all[i]] = [self most:all[i + 1] of:all[i]];
    }
  }
  _sections = sections;
  _rows = rows;
}

// ---------------------------------------------------------------- what it deletes
- (void)ask:(NSString *)question text:(NSString *)text verb:(NSString *)verb request:(NSDictionary *)request then:(void (^)(NSDictionary *reply))done {
  if (_window.attachedSheet) {
    return;
  }
  NSAlert *alert = SRDeletingAlert(question, text, verb, nil);
  [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
    if (response != NSAlertFirstButtonReturn) {
      return;
    }
    SRAskOwn(request, ^(NSDictionary *reply) {
      NSString *problem = SRWhyNotDeleted(request, reply);
      if (problem) {
        [SRAlert(@"It can’t be deleted", problem) beginSheetModalForWindow:self->_window completionHandler:nil];
      } else {
        done(reply);
      }
      [self readAgain];
    });
  }];
}
- (void)deleteProfile:(NSString *)profile {
  NSString *app = _app.identifier;
  [self ask:profile ? [NSString stringWithFormat:@"Delete the profile “%@” of %@?", profile, _app.name] : [NSString stringWithFormat:@"Delete the data of %@ in Default?", _app.name]
         text:profile ? @"Its files, app groups and keychain items are deleted. Saved states stay." : @"Its files and settings are deleted. App groups, keychain items and saved states stay."
         verb:@"Delete"
      request:@{@"action" : @"profiles", @"app" : app, @"delete" : @[ profile ?: @"default" ]}
         then:^(NSDictionary *reply) {
           if (profile) {
             [SRRunOptions forget:app profile:profile];
           }
         }];
}
- (void)deleteState:(NSString *)name {
  [self ask:[NSString stringWithFormat:@"Delete the saved state “%@” of %@?", name, _app.name]
         text:@"The app’s profiles stay as they are."
         verb:@"Delete"
      request:@{@"action" : @"state", @"do" : @"delete", @"app" : _app.identifier, @"name" : name}
         then:^(NSDictionary *reply){}];
}
@end
