// hub.m — see hub.h.
#import "hub.h"
#import "running/running.h"

static const NSSize kCard = { 220, 436 };
static NSString *const kSimulators = @"simulators";

static NSTextField *Label(NSFont *font, NSColor *color) {
  NSTextField *l = [NSTextField labelWithString:@""];
  l.font = font;
  l.textColor = color;
  l.lineBreakMode = NSLineBreakByTruncatingMiddle;
  [l setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  return l;
}

// ---------------------------------------------------------------- one app or simulator
@interface SRHubCard : NSCollectionViewItem
@property NSImageView *screen;
@property NSTextField *name;
@property NSArray<NSTextField *> *lines;
@property NSButton *open, *quit;
@end
@implementation SRHubCard
- (void)loadView {
  NSBox *box = [NSBox new];
  box.boxType = NSBoxCustom;
  box.titlePosition = NSNoTitle;
  box.cornerRadius = 12;
  box.borderWidth = 0;
  box.fillColor = NSColor.quaternarySystemFillColor;
  _screen = [NSImageView new];
  _screen.imageScaling = NSImageScaleProportionallyDown;
  [_screen setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
  [_screen setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  [_screen setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
  _name = Label([NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSColor.labelColor);
  NSMutableArray<NSTextField *> *lines = [NSMutableArray array];
  for (int i = 0; i < 5; i++) {
    [lines addObject:Label([NSFont systemFontOfSize:11], NSColor.secondaryLabelColor)];
  }
  lines.lastObject.lineBreakMode = NSLineBreakByTruncatingHead;   // a folder: its end tells more
  _lines = lines;
  _open = [NSButton buttonWithTitle:@"Open" target:nil action:nil];
  _quit = [NSButton buttonWithTitle:@"Quit" target:nil action:nil];
  NSStackView *buttons = [NSStackView stackViewWithViews:@[ _open, _quit ]];
  buttons.distribution = NSStackViewDistributionFillEqually;
  NSStackView *stack = [NSStackView stackViewWithViews:[[@[ _screen, _name ] arrayByAddingObjectsFromArray:lines] arrayByAddingObject:buttons]];
  stack.orientation = NSUserInterfaceLayoutOrientationVertical;
  stack.alignment = NSLayoutAttributeCenterX;
  stack.spacing = 3;
  [stack setCustomSpacing:8 afterView:_screen];
  [stack setCustomSpacing:8 afterView:lines.lastObject];
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [box.contentView addSubview:stack];
  [NSLayoutConstraint activateConstraints:@[
    [stack.topAnchor constraintEqualToAnchor:box.contentView.topAnchor constant:12],
    [stack.bottomAnchor constraintEqualToAnchor:box.contentView.bottomAnchor constant:-12],
    [stack.leadingAnchor constraintEqualToAnchor:box.contentView.leadingAnchor constant:12],
    [stack.trailingAnchor constraintEqualToAnchor:box.contentView.trailingAnchor constant:-12],
    [buttons.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
  ]];
  self.view = box;
}
@end

// ---------------------------------------------------------------- one SimRun, or "Simulators"
@interface SRHubHeader : NSView <NSCollectionViewElement>
@property NSTextField *title, *detail;
@property NSButton *quit;
@end
@implementation SRHubHeader
- (instancetype)initWithFrame:(NSRect)frame {
  if ((self = [super initWithFrame:frame])) {
    _title = Label([NSFont systemFontOfSize:15 weight:NSFontWeightSemibold], NSColor.labelColor);
    _detail = Label([NSFont systemFontOfSize:11], NSColor.secondaryLabelColor);
    _quit = [NSButton buttonWithTitle:@"Quit SimRun" target:nil action:nil];
    _quit.controlSize = NSControlSizeSmall;
    [_title setContentCompressionResistancePriority:NSLayoutPriorityDefaultHigh forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *stack = [NSStackView stackViewWithViews:@[ _title, _detail, _quit ]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
      [stack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
      [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:20],
      [stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-20],
    ]];
  }
  return self;
}
@end

// ---------------------------------------------------------------- the window
@implementation SRHub {
  NSWindow *_window;
  NSCollectionView *_grid;
  NSTextField *_empty;
  NSCollectionViewDiffableDataSource<NSString *, NSString *> *_source;
  NSDictionary<NSString *, NSDictionary *> *_servers;   // by section, but for the simulators'
  NSDictionary<NSString *, NSDictionary *> *_things;    // apps and simulators, by item
  NSMutableDictionary<NSString *, NSImage *> *_screens;
  dispatch_queue_t _queue;                              // where running.h may block
  BOOL _looking;
  int _round;
}
+ (instancetype)shared {
  static SRHub *hub;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    hub = [SRHub new];
  });
  return hub;
}

- (void)buildWindow {
  _queue = dispatch_queue_create("dev.simrun.hub", DISPATCH_QUEUE_SERIAL);
  _screens = [NSMutableDictionary dictionary];
  _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 980, 720)
      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
      backing:NSBackingStoreBuffered defer:NO];
  _window.title = @"Hub";
  _window.releasedWhenClosed = NO;
  _window.contentMinSize = NSMakeSize(kCard.width + 60, 300);
  NSCollectionViewFlowLayout *layout = [NSCollectionViewFlowLayout new];
  layout.itemSize = kCard;
  layout.sectionInset = NSEdgeInsetsMake(4, 20, 20, 20);
  layout.minimumInteritemSpacing = layout.minimumLineSpacing = 14;
  layout.headerReferenceSize = NSMakeSize(0, 44);
  _grid = [NSCollectionView new];
  _grid.collectionViewLayout = layout;
  _grid.backgroundColors = @[ NSColor.clearColor ];
  [_grid registerClass:SRHubCard.class forItemWithIdentifier:@"card"];
  [_grid registerClass:SRHubHeader.class forSupplementaryViewOfKind:NSCollectionElementKindSectionHeader withIdentifier:@"header"];
  __weak SRHub *weakSelf = self;
  _source = [[NSCollectionViewDiffableDataSource alloc] initWithCollectionView:_grid
      itemProvider:^NSCollectionViewItem *(NSCollectionView *grid, NSIndexPath *path, NSString *item) {
    SRHubCard *card = [grid makeItemWithIdentifier:@"card" forIndexPath:path];
    [weakSelf fill:card with:item];
    return card;
  }];
  _source.supplementaryViewProvider = ^NSView *(NSCollectionView *grid, NSString *kind, NSIndexPath *path) {
    SRHubHeader *header = [grid makeSupplementaryViewOfKind:kind withIdentifier:@"header" forIndexPath:path];
    [weakSelf fillHeader:header at:path.section];
    return header;
  };
  NSScrollView *scroll = [NSScrollView new];
  scroll.documentView = _grid;
  scroll.hasVerticalScroller = YES;
  scroll.drawsBackground = NO;
  _window.contentView = scroll;
  _empty = Label([NSFont systemFontOfSize:15], NSColor.secondaryLabelColor);
  _empty.stringValue = @"No apps in any SimRun, and no booted simulators";
  _empty.translatesAutoresizingMaskIntoConstraints = NO;
  _empty.hidden = YES;
  [scroll addSubview:_empty];
  [_empty.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor].active = YES;
  [_empty.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor].active = YES;
  [_window center];
  _window.frameAutosaveName = @"SRHub";
  [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t) {
    [weakSelf lookIfVisible];
  }];
}

- (void)show {
  if (!_window) {
    [self buildWindow];
  }
  if (NSApp.activationPolicy != NSApplicationActivationPolicyRegular) {
    NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
  }
  [_window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
  _round = 0;
  [self look];
}

// ---------------------------------------------------------------- looking around
- (void)lookIfVisible {
  if (_window.occlusionState & NSWindowOcclusionStateVisible) {
    [self look];
  }
}
- (void)look {
  if (_looking) {
    return;
  }
  _looking = YES;
  BOOL simulatorsToo = _round++ % 4 == 0;   // simctl takes its time
  dispatch_async(_queue, ^{
    NSArray *servers = SRRunningServers(), *simulators = SRBootedSimulators();
    dispatch_async(dispatch_get_main_queue(), ^{
      [self showServers:servers simulators:simulators];
    });
    for (NSDictionary *s in servers) {
      for (NSDictionary *app in s[@"apps"]) {
        NSData *jpeg = SRAskServer(s[@"socket"], @{ @"action": @"preview", @"instance": [app[@"pid"] description], @"height": @560 })[@"jpeg"];
        [self setScreen:jpeg of:[app[@"pid"] description]];
      }
    }
    for (NSDictionary *s in simulatorsToo ? simulators : @[]) {
      [self setScreen:SRSimulatorScreenshot(s) of:s[@"udid"]];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_looking = NO;
    });
  });
}

- (void)setScreen:(NSData *)jpeg of:(NSString *)item {
  NSImage *image = jpeg ? [[NSImage alloc] initWithData:jpeg] : nil;
  if (!image) {
    return;
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    self->_screens[item] = image;
    [self refresh:item];
  });
}

- (void)showServers:(NSArray<NSDictionary *> *)servers simulators:(NSArray<NSDictionary *> *)simulators {
  NSMutableDictionary *things = [NSMutableDictionary dictionary], *bySection = [NSMutableDictionary dictionary];
  NSDiffableDataSourceSnapshot<NSString *, NSString *> *snapshot = [NSDiffableDataSourceSnapshot new];
  servers = [servers sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {   // this one first
    BOOL mine = [a[@"pid"] intValue] == getpid(), other = [b[@"pid"] intValue] == getpid();
    return mine != other ? (mine ? NSOrderedAscending : NSOrderedDescending) : [a[@"place"] compare:b[@"place"]];
  }];
  for (NSDictionary *s in servers) {
    NSString *section = [s[@"pid"] description];
    bySection[section] = s;
    [snapshot appendSectionsWithIdentifiers:@[ section ]];
    for (NSDictionary *app in s[@"apps"]) {
      NSMutableDictionary *thing = [app mutableCopy];
      thing[@"socket"] = s[@"socket"];
      thing[@"server"] = s[@"pid"];
      NSString *item = [app[@"pid"] description];
      things[item] = thing;
      [snapshot appendItemsWithIdentifiers:@[ item ] intoSectionWithIdentifier:section];
    }
  }
  if (simulators.count) {
    [snapshot appendSectionsWithIdentifiers:@[ kSimulators ]];
    for (NSDictionary *s in [simulators sortedArrayUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"started" ascending:YES] ]]) {
      things[s[@"udid"]] = s;
      [snapshot appendItemsWithIdentifiers:@[ s[@"udid"] ] intoSectionWithIdentifier:kSimulators];
    }
  }
  _things = things;
  _servers = bySection;
  for (NSString *gone in _screens.allKeys) {
    if (!things[gone]) {
      [_screens removeObjectForKey:gone];
    }
  }
  _empty.hidden = things.count > 0;
  [_source applySnapshot:snapshot animatingDifferences:NO];
  for (NSString *item in things) {
    [self refresh:item];
  }
  for (NSIndexPath *path in [_grid indexPathsForVisibleSupplementaryElementsOfKind:NSCollectionElementKindSectionHeader]) {
    [self fillHeader:(SRHubHeader *)[_grid supplementaryViewForElementKind:NSCollectionElementKindSectionHeader atIndexPath:path] at:path.section];
  }
}

- (void)refresh:(NSString *)item {
  NSIndexPath *path = [_source indexPathForItemIdentifier:item];
  SRHubCard *card = path ? (SRHubCard *)[_grid itemAtIndexPath:path] : nil;
  if (card) {
    [self fill:card with:item];
  }
}

- (void)fill:(SRHubCard *)card with:(NSString *)item {
  NSDictionary *t = _things[item];
  BOOL simulator = t[@"udid"] != nil;
  NSString *runs = [NSString stringWithFormat:@"runs %@", SRDescribeDuration(-[t[@"started"] timeIntervalSinceNow])];
  NSString *memory = SRDescribeMemory([t[@"memory"] unsignedLongLongValue]);
  NSString *who = t[@"owner"] ? [NSString stringWithFormat:simulator ? @"used by %@" : @"started by %@", t[@"owner"]] : simulator ? @"no program is using it now" : @"";
  double unused = -[t[@"lastUsed"] timeIntervalSinceNow];
  if (t[@"lastUsed"] && unused >= 60) {
    runs = [runs stringByAppendingFormat:@", unused %@", SRDescribeDuration(unused)];
  }
  card.screen.image = _screens[item];
  card.name.stringValue = t[@"title"] ?: t[@"name"] ?: @"";
  NSString *what = !simulator ? t[@"device"] ?: @"" : [t[@"apps"] count] ? [t[@"apps"] componentsJoinedByString:@", "] : @"no app runs";
  NSArray *texts = @[ what, [t[@"runtime"] stringByAppendingString:t[@"headless"] ? @", no window" : @""], [NSString stringWithFormat:@"%@, %@", runs, memory], who, t[@"cwd"] ? SRDescribeFolder(t[@"cwd"]) : @"" ];
  for (NSUInteger i = 0; i < texts.count; i++) {
    card.lines[i].stringValue = texts[i];
    card.lines[i].toolTip = texts[i];
  }
  card.quit.title = simulator ? @"Shut Down" : @"Quit";
  card.open.toolTip = simulator ? @"Opens it in Xcode's Device Hub, which shuts down every simulator when it quits" : nil;
  for (NSButton *b in @[ card.open, card.quit ]) {
    b.identifier = item;
    b.target = self;
  }
  card.open.action = @selector(open:);
  card.quit.action = @selector(quit:);
}

- (void)fillHeader:(SRHubHeader *)header at:(NSInteger)section {
  NSString *name = _source.snapshot.sectionIdentifiers[section];
  NSDictionary *s = _servers[name];
  header.title.stringValue = !s ? @"Simulators" : [s[@"pid"] intValue] == getpid() ? @"This SimRun" : @"SimRun";
  uint64_t memory = [s[@"memory"] unsignedLongLongValue];
  if (!s) {
    for (NSString *item in _things) {
      memory += _things[item][@"udid"] ? [_things[item][@"memory"] unsignedLongLongValue] : 0;
    }
  }
  NSString *state = s[@"error"] ?: s && ![s[@"apps"] count] ? @"no apps" : nil;
  NSArray *parts = [@[ s ? SRDescribeFolder(s[@"place"]) : @"", SRDescribeMemory(memory), state ?: @"" ]
      filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
  header.detail.stringValue = [parts componentsJoinedByString:@", "];
  header.quit.hidden = !s || [s[@"pid"] intValue] == getpid();
  header.quit.identifier = name;
  header.quit.target = self;
  header.quit.action = @selector(quitServer:);
}

// ---------------------------------------------------------------- buttons
- (void)run:(NSString *(^)(void))work {   // work returns what went wrong
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *problem = work();
    dispatch_async(dispatch_get_main_queue(), ^{
      if (problem) {
        NSAlert *al = [NSAlert new];
        al.messageText = @"That didn't work";
        al.informativeText = problem;
        [al beginSheetModalForWindow:self->_window completionHandler:nil];
      }
      [self look];
    });
  });
}

- (void)open:(NSButton *)sender {
  NSString *item = sender.identifier;
  NSDictionary *t = _things[item];
  if (t[@"udid"]) {
    NSURL *url = [NSURL URLWithString:[@"devices://device/open?id=" stringByAppendingString:t[@"udid"]]];
    if (![NSWorkspace.sharedWorkspace openURL:url]) {   // before Xcode 27
      [self run:^NSString * {
        NSTask *task = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/open" arguments:@[ @"-a", @"Simulator", @"--args", @"-CurrentDeviceUDID", t[@"udid"] ]];
        [task waitUntilExit];
        return task.terminationStatus ? @"Neither Xcode's Device Hub nor Simulator could be opened." : nil;
      }];
    }
    return;
  }
  if (@available(macOS 14.0, *)) {
    NSRunningApplication *server = [NSRunningApplication runningApplicationWithProcessIdentifier:[t[@"server"] intValue]];
    if (server) {
      [NSApp yieldActivationToApplication:server];
    }
  }
  [self run:^NSString * {
    return SRAskServer(t[@"socket"], @{ @"action": @"front", @"instance": item })[@"error"];
  }];
}

- (void)quit:(NSButton *)sender {
  NSString *item = sender.identifier;
  NSDictionary *t = _things[item];
  [self run:^NSString * {
    return t[@"udid"] ? SRShutDownSimulator(t).localizedDescription : SRAskServer(t[@"socket"], @{ @"action": @"quit", @"instance": item })[@"error"];
  }];
}

- (void)quitServer:(NSButton *)sender {
  NSDictionary *s = _servers[sender.identifier];
  NSAlert *al = [NSAlert new];
  al.messageText = [NSString stringWithFormat:@"Quit the SimRun of %@?", SRDescribeFolder(s[@"place"])];
  al.informativeText = [s[@"apps"] count] ? [NSString stringWithFormat:@"Its apps quit too: %@.", [[s[@"apps"] valueForKey:@"title"] componentsJoinedByString:@", "]]
                                          : @"No app runs in it.";
  [al addButtonWithTitle:@"Quit"];
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
    if (response == NSAlertFirstButtonReturn) {
      [self run:^NSString * {
        if (SRAskServer(s[@"socket"], @{ @"action": @"stop" })[@"error"]) {   // it hangs
          kill([s[@"pid"] intValue], SIGKILL);
        }
        return nil;
      }];
    }
  }];
}
@end
