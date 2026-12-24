// hub.m — see hub.h.
#import "hub.h"
#import "card.h"
#import "running/running.h"

static const CGFloat kMargin = 20, kGap = 14;
static NSToolbarItemIdentifier const kStopItem = @"stop-unused", kSearchItem = @"search";

// ---------------------------------------------------------------- the grid
// Cards as wide as fills the window with as many as fit side by side.
@interface SRHubLayout : NSCollectionViewFlowLayout
@end
@implementation SRHubLayout {
  CGFloat _width;   // what the cards fit into
}
- (instancetype)init {
  if ((self = [super init])) {
    self.sectionInset = NSEdgeInsetsMake(4, kMargin, 16, kMargin);
    self.minimumInteritemSpacing = self.minimumLineSpacing = kGap;
    self.headerReferenceSize = NSMakeSize(0, kSRHeaderHeight);
  }
  return self;
}
- (void)fit:(CGFloat)width {
  _width = width;
  CGFloat room = width - 2 * kMargin + kGap - 1, columns = MAX(floor(room / (kSRCardMinWidth + kGap)), 1);
  self.itemSize = NSMakeSize(MAX(floor(room / columns) - kGap, 1), kSRCardHeight);
}
- (void)prepareLayout {
  [self fit:NSWidth(self.collectionView.enclosingScrollView.contentView.bounds)];   // its own bounds follow later
  [super prepareLayout];
}
- (BOOL)shouldInvalidateLayoutForBoundsChange:(NSRect)bounds {
  if (NSWidth(bounds) == _width) {
    return [super shouldInvalidateLayoutForBoundsChange:bounds];
  }
  [self fit:NSWidth(bounds)];
  return YES;
}
@end

// The arrow keys move the selection; Return opens it, Delete stops it, ⌘F searches, and a card has a context menu.
@interface SRHubGrid : NSCollectionView
@property (copy) void (^onKey)(unichar key);
@property (copy) dispatch_block_t onFind;
@property (copy) NSMenu *(^menuForItem)(NSIndexPath *path);
@end
@implementation SRHubGrid
- (void)keyDown:(NSEvent *)event {
  unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
  if ((key == NSCarriageReturnCharacter || key == NSEnterCharacter || key == NSDeleteCharacter) && self.selectionIndexPaths.count) {
    self.onKey(key);
    return;
  }
  [super keyDown:event];
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
  if ((event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) == NSEventModifierFlagCommand && [event.charactersIgnoringModifiers isEqual:@"f"]) {
    self.onFind();
    return YES;
  }
  return [super performKeyEquivalent:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
  NSIndexPath *path = [self indexPathForItemAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
  if (!path) {
    return nil;
  }
  self.selectionIndexPaths = [NSSet setWithObject:path];
  return self.menuForItem(path);
}
@end

// ---------------------------------------------------------------- the window
@interface SRHub () <NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate>
@end
@implementation SRHub {
  SRHubGrid *_grid;
  NSStackView *_empty;
  NSTextField *_emptyTitle, *_emptyText;
  NSButton *_stopUnused;
  NSSearchToolbarItem *_searchItem;
  NSCollectionViewDiffableDataSource<NSString *, NSString *> *_source;
  NSArray *_shown;                                   // the sections and items in the grid
  NSDictionary<NSString *, SRThings *> *_groups;     // by section
  NSDictionary<NSString *, SRThing *> *_things;      // by item
  BOOL _refreshing;
}
static SRHub *hub;
+ (instancetype)shared {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    hub = [[SRHub alloc] initWithWatch:[SRWatch new]];
  });
  return hub;
}

- (instancetype)initWithWatch:(SRWatch *)watch {
  if (!(self = [super init])) {
    return nil;
  }
  _watch = watch;
  __weak SRHub *weakSelf = self;
  watch.onChange = ^{
    [weakSelf refreshSoon];
  };
  watch.wantsPicture = ^BOOL(SRThing *thing) {
    return [weakSelf cardOf:thing.identifier] != nil;
  };
  _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 980, 720)
      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
      backing:NSBackingStoreBuffered defer:YES];
  _window.title = @"Hub";
  _window.releasedWhenClosed = NO;
  _window.contentMinSize = NSMakeSize(kSRCardMinWidth + 2 * kMargin + 1, 320);
  _window.delegate = self;
  _grid = [SRHubGrid new];
  _grid.collectionViewLayout = [SRHubLayout new];
  _grid.backgroundColors = @[ NSColor.clearColor ];
  _grid.selectable = YES;
  _grid.accessibilityLabel = @"Running apps and simulators";
  _grid.onKey = ^(unichar key) {
    [weakSelf key:key];
  };
  _grid.onFind = ^{
    [weakSelf find];
  };
  _grid.menuForItem = ^NSMenu *(NSIndexPath *path) {
    return [weakSelf menuAt:path];
  };
  [_grid registerClass:SRHubCard.class forItemWithIdentifier:@"card"];
  [_grid registerClass:SRHubHeader.class forSupplementaryViewOfKind:NSCollectionElementKindSectionHeader withIdentifier:@"header"];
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
  NSView *content = [NSView new];
  scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [content addSubview:scroll];
  _window.contentView = content;
  scroll.frame = content.bounds;

  _emptyTitle = [NSTextField labelWithString:@""];
  _emptyTitle.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
  _emptyText = [NSTextField wrappingLabelWithString:@""];
  _emptyText.font = [NSFont systemFontOfSize:13];
  for (NSTextField *l in @[ _emptyTitle, _emptyText ]) {
    l.textColor = NSColor.secondaryLabelColor;
    l.alignment = NSTextAlignmentCenter;
    l.selectable = NO;
  }
  _empty = [NSStackView stackViewWithViews:@[ _emptyTitle, _emptyText ]];
  _empty.orientation = NSUserInterfaceLayoutOrientationVertical;
  _empty.translatesAutoresizingMaskIntoConstraints = NO;
  [content addSubview:_empty];
  [NSLayoutConstraint activateConstraints:@[
    [_empty.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
    [_empty.centerYAnchor constraintEqualToAnchor:content.safeAreaLayoutGuide.centerYAnchor],
    [_empty.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor constant:-2 * kMargin],
    [_emptyText.widthAnchor constraintLessThanOrEqualToConstant:360],
  ]];

  _stopUnused = [NSButton buttonWithTitle:@"" target:self action:@selector(stopUnused:)];
  _stopUnused.bezelStyle = NSBezelStyleToolbar;
  NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:@"SRHubToolbar"];
  toolbar.delegate = self;
  toolbar.displayMode = NSToolbarDisplayModeIconOnly;
  _window.toolbarStyle = NSWindowToolbarStyleUnified;
  _window.toolbar = toolbar;
  _window.initialFirstResponder = _grid;
  [self refresh];
  return self;
}

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
  return @[ NSToolbarFlexibleSpaceItemIdentifier, kStopItem, kSearchItem ];
}
- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
  return [self toolbarDefaultItemIdentifiers:toolbar];
}
- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSToolbarItemIdentifier)ident willBeInsertedIntoToolbar:(BOOL)flag {
  if ([ident isEqualToString:kSearchItem]) {
    _searchItem = [[NSSearchToolbarItem alloc] initWithItemIdentifier:ident];
    _searchItem.searchField.placeholderString = @"App, device, agent or branch";
    _searchItem.searchField.delegate = self;
    _searchItem.preferredWidthForSearchField = 220;
    return _searchItem;
  }
  NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:ident];
  item.view = _stopUnused;
  item.label = @"Stop Unused";
  item.menuFormRepresentation = [[NSMenuItem alloc] initWithTitle:@"Stop Unused…" action:@selector(stopUnused:) keyEquivalent:@""];
  item.menuFormRepresentation.target = self;
  return item;
}

- (void)show {
  if (!_window.visible) {
    [_window center];
    _window.frameAutosaveName = @"SRHub";
  }
  if (NSApp.activationPolicy != NSApplicationActivationPolicyRegular) {
    NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
  }
  _watch.watching = YES;
  [_window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}
+ (BOOL)isOpen {
  return hub.window.visible || hub.window.miniaturized;
}
- (void)windowDidChangeOcclusionState:(NSNotification *)n {
  _watch.watching = (_window.occlusionState & NSWindowOcclusionStateVisible) != 0;
}
- (void)windowWillClose:(NSNotification *)n {
  _watch.watching = NO;
  if (self.onClose) {
    dispatch_async(dispatch_get_main_queue(), self.onClose);
  }
}

// ---------------------------------------------------------------- what it shows
- (void)refreshSoon {
  if (_refreshing) {
    return;
  }
  _refreshing = YES;
  dispatch_async(dispatch_get_main_queue(), ^{
    self->_refreshing = NO;
    [self refresh];
  });
}

- (void)setSearch:(NSString *)search {
  _search = [search copy];
  [self refresh];
}
- (void)controlTextDidChange:(NSNotification *)n {
  self.search = _searchItem.searchField.stringValue;
}
- (void)find {
  [_searchItem beginSearchInteraction];
}
- (BOOL)thing:(SRThing *)t in:(SRThings *)group matches:(NSString *)search {
  NSDictionary *i = t.info;
  NSMutableArray *words = [@[ i[@"title"] ?: @"", i[@"name"] ?: @"", i[@"device"] ?: @"", i[@"runtime"] ?: @"", i[@"profile"] ?: @"", i[@"udid"] ?: @"",
                              @(t.pid).description, t.user ?: @"" ] mutableCopy];
  if (t.simulator) {
    [words addObjectsFromArray:i[@"apps"] ?: @[]];
  }
  for (NSString *folder in @[ t.userFolder ?: @"", group.server[@"place"] ?: @"" ]) {
    [words addObject:folder.length ? SRDescribeFolder(folder) : @""];
  }
  return [[words componentsJoinedByString:@"\n"] localizedCaseInsensitiveContainsString:search];
}

- (void)refresh {
  NSMutableDictionary *things = [NSMutableDictionary dictionary], *groups = [NSMutableDictionary dictionary];
  NSMutableArray *shown = [NSMutableArray array];
  NSDiffableDataSourceSnapshot<NSString *, NSString *> *snapshot = [NSDiffableDataSourceSnapshot new];
  unsigned long apps = 0, simulators = 0;
  uint64_t memory = 0;
  for (SRThings *g in _watch.groups) {
    NSMutableArray *items = [NSMutableArray array];
    memory += g.server ? g.memory : 0;
    for (SRThing *t in g.all) {
      apps += !t.simulator && t.state != SRThingEnded;
      simulators += t.simulator && t.state != SRThingEnded;
      memory += t.state == SRThingEnded ? 0 : t.memory;
      if (!_search.length || [self thing:t in:g matches:_search]) {
        things[t.identifier] = t;
        [items addObject:t.identifier];
      }
    }
    if (_search.length && !items.count) {
      continue;
    }
    groups[g.identifier] = g;
    [snapshot appendSectionsWithIdentifiers:@[ g.identifier ]];
    [snapshot appendItemsWithIdentifiers:items intoSectionWithIdentifier:g.identifier];
    [shown addObject:@[ g.identifier, items ]];
  }
  _things = things;
  _groups = groups;
  if (![shown isEqual:_shown]) {
    _shown = shown;
    [_source applySnapshot:snapshot animatingDifferences:_window.visible && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion];
  }
  for (NSIndexPath *path in [_grid indexPathsForVisibleItems]) {
    [self fill:(SRHubCard *)[_grid itemAtIndexPath:path] with:[_source itemIdentifierForIndexPath:path]];
  }
  for (NSIndexPath *path in [_grid indexPathsForVisibleSupplementaryElementsOfKind:NSCollectionElementKindSectionHeader]) {
    [self fillHeader:(SRHubHeader *)[_grid supplementaryViewForElementKind:NSCollectionElementKindSectionHeader atIndexPath:path] at:path.section];
  }

  NSString *subtitle = [NSString stringWithFormat:@"%lu app%s, %lu simulator%s, %@", apps, apps == 1 ? "" : "s", simulators,
                                                  simulators == 1 ? "" : "s", SRDescribeMemory(memory)];
  if (![_window.subtitle isEqualToString:subtitle]) {
    _window.subtitle = subtitle;
  }
  unsigned long unused = _watch.leftBehind.count;
  NSString *title = unused ? [NSString stringWithFormat:@"Stop %lu Unused…", unused] : @"Stop Unused…";
  if (![_stopUnused.title isEqualToString:title]) {
    _stopUnused.title = title;
  }
  _stopUnused.enabled = unused > 0;
  _stopUnused.toolTip = [NSString stringWithFormat:unused ? @"Stops what has no window and nobody has used for %@. It asks first."
                                                          : @"Everything has a window or was used in the last %@", SRDescribeDuration(kSRLeftBehind)];
  _empty.hidden = shown.count > 0;
  _emptyTitle.stringValue = _search.length ? [NSString stringWithFormat:@"Nothing matches “%@”", _search] : _watch.ready ? @"Nothing is running" : @"Looking around…";
  _emptyText.stringValue = _search.length || !_watch.ready ? @"" : @"The apps of every SimRun on this Mac and all booted simulators show up here by themselves.";
}

- (SRHubCard *)cardOf:(NSString *)item {
  NSIndexPath *path = [_source indexPathForItemIdentifier:item];
  return path ? (SRHubCard *)[_grid itemAtIndexPath:path] : nil;
}
- (void)fill:(SRHubCard *)card with:(NSString *)item {
  SRThing *t = item ? _things[item] : nil;
  if (!card || !t) {
    return;
  }
  for (SRThings *g in _groups.allValues) {
    if ([g.all containsObject:t]) {
      [card show:t in:g];
    }
  }
  for (NSButton *b in @[ card.open, card.stop ]) {
    b.identifier = item;
    b.target = self;
  }
  card.open.action = @selector(open:);
  card.stop.action = @selector(stop:);
}
- (void)fillHeader:(SRHubHeader *)header at:(NSInteger)section {
  NSArray *sections = _source.snapshot.sectionIdentifiers;
  SRThings *g = section < (NSInteger)sections.count ? _groups[sections[section]] : nil;
  if (!header || !g) {
    return;
  }
  [header show:g];
  header.stop.identifier = g.identifier;
  header.stop.target = self;
  header.stop.action = @selector(stopServer:);
}

// ---------------------------------------------------------------- what can be done
// The senders are a button, or a menu item, whose identifier is the item's.
- (void)open:(id<NSUserInterfaceItemIdentification>)sender {
  SRThing *t = _things[sender.identifier];
  if (t.simulator) {
    [self openSimulator:t];
    return;
  }
  NSDictionary *server = [self groupOf:t].server;
  if (!server) {
    return;
  }
  if (@available(macOS 14.0, *)) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:[server[@"pid"] intValue]];
    if (app) {
      [NSApp yieldActivationToApplication:app];
    }
  }
  NSString *instance = @(t.pid).description;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *problem = SRAskServer(server[@"socket"], @{ @"action": @"front", @"instance": instance }, 5)[@"error"];
    dispatch_async(dispatch_get_main_queue(), ^{
      if (problem) {
        [self->_watch thing:t failed:problem];
      }
    });
  });
}
- (void)openSimulator:(SRThing *)t {
  if ([NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[@"devices://device/open?id=" stringByAppendingString:t.identifier]]]) {
    return;
  }
  NSURL *simulator = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.iphonesimulator"];   // before Xcode 27
  if (!simulator) {
    [_watch thing:t failed:@"Neither Xcode's Device Hub nor Simulator is there to open it"];
    return;
  }
  NSWorkspaceOpenConfiguration *how = [NSWorkspaceOpenConfiguration configuration];
  how.arguments = @[ @"-CurrentDeviceUDID", t.identifier ];
  [NSWorkspace.sharedWorkspace openApplicationAtURL:simulator configuration:how completionHandler:^(NSRunningApplication *app, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (error) {
        [self->_watch thing:t failed:error.localizedDescription];
      }
    });
  }];
}
- (SRThings *)groupOf:(SRThing *)thing {
  for (SRThings *g in _groups.allValues) {
    if ([g.all containsObject:thing]) {
      return g;
    }
  }
  return nil;
}

- (void)ask:(NSString *)question about:(NSString *)text button:(NSString *)button then:(dispatch_block_t)block {
  NSAlert *al = [NSAlert new];
  al.messageText = question;
  al.informativeText = text;
  [al addButtonWithTitle:button].hasDestructiveAction = YES;
  [al addButtonWithTitle:@"Cancel"];
  [al beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
    if (response == NSAlertFirstButtonReturn) {
      block();
    }
  }];
}

- (void)stop:(id<NSUserInterfaceItemIdentification>)sender {
  SRThing *t = _things[sender.identifier];
  if (t.overdue) {
    [_watch force:t];
  } else if (t.simulator && t.usedNow) {
    NSString *where = t.userFolder ? [NSString stringWithFormat:@" (%@)", SRShortFolder(t.userFolder)] : @"";
    [self ask:[NSString stringWithFormat:@"Shut down %@?", t.info[@"name"]]
        about:[NSString stringWithFormat:@"%@%@ is using it right now, and what it does there will fail.", t.user, where] button:@"Shut Down" then:^{
      [self->_watch stop:t];
    }];
  } else if (t) {
    [_watch stop:t];
  }
}

- (void)stopServer:(NSButton *)sender {
  SRThings *g = _groups[sender.identifier];
  BOOL force = g.overdue || !g.answers;
  NSString *apps = g.all.count ? [NSString stringWithFormat:@"Its apps quit too: %@.", [[g.all valueForKeyPath:@"info.title"] componentsJoinedByString:@", "]]
                               : @"No app runs in it.";
  [self ask:[NSString stringWithFormat:force ? @"Force “%@” to quit?" : @"Quit “%@”?", SRPlaceOf(g)] about:apps button:force ? @"Force Quit" : @"Quit" then:^{
    if (force) {
      [self->_watch forceServer:g];
    } else {
      [self->_watch stopServer:g];
    }
  }];
}

- (void)stopUnused:(id)sender {
  NSArray<SRThing *> *things = _watch.leftBehind;
  if (!things.count) {
    return;
  }
  NSMutableArray *lines = [NSMutableArray array];
  uint64_t memory = 0;
  for (SRThing *t in things) {
    memory += t.memory;
    if (lines.count < 15) {
      [lines addObject:[NSString stringWithFormat:@"%@ (%@), unused for %@", t.info[t.simulator ? @"name" : @"title"], t.simulator ? @"simulator" : t.info[@"device"],
                                                  SRDescribeDuration(t.unused)]];
    }
  }
  if (things.count > lines.count) {
    [lines addObject:[NSString stringWithFormat:@"and %lu more", (unsigned long)(things.count - lines.count)]];
  }
  NSString *text = [NSString stringWithFormat:@"%@\n\nThat frees about %@. What someone uses again before you confirm keeps running.",
                                              [lines componentsJoinedByString:@"\n"], SRDescribeMemory(memory)];
  [self ask:things.count == 1 ? @"Stop what nobody uses?" : [NSString stringWithFormat:@"Stop %lu that nobody uses?", (unsigned long)things.count]
      about:text button:@"Stop" then:^{
    [self->_watch stopLeftBehind:things];
  }];
}

- (void)key:(unichar)key {
  NSString *item = [_source itemIdentifierForIndexPath:_grid.selectionIndexPaths.anyObject];
  SRHubCard *card = [self cardOf:item];
  [key == NSDeleteCharacter ? card.stop : card.open performClick:nil];   // does nothing while it is off
}

- (NSMenu *)menuAt:(NSIndexPath *)path {
  NSString *item = [_source itemIdentifierForIndexPath:path];
  SRHubCard *card = [self cardOf:item];
  SRThing *t = _things[item];
  NSMenu *menu = [NSMenu new];
  menu.autoenablesItems = NO;
  void (^add)(NSString *, SEL, BOOL) = ^(NSString *title, SEL action, BOOL enabled) {
    NSMenuItem *it = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    it.target = self;
    it.identifier = item;
    it.enabled = enabled;
  };
  add(card.open.title, @selector(open:), card.open.enabled);
  add(card.stop.title, @selector(stop:), card.stop.enabled);
  [menu addItem:NSMenuItem.separatorItem];
  if (!t.simulator) {
    add(@"Show Log", @selector(showLog:), t.info[@"log"] != nil);
  }
  add(@"Show Folder in Finder", @selector(showFolder:), t.userFolder != nil);
  add(t.simulator ? @"Copy UDID" : @"Copy Process ID", @selector(copyID:), YES);
  return menu;
}
- (void)showLog:(NSMenuItem *)sender {
  [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:_things[sender.identifier].info[@"log"]]];
}
- (void)showFolder:(NSMenuItem *)sender {
  [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:_things[sender.identifier].userFolder]];
}
- (void)copyID:(NSMenuItem *)sender {
  SRThing *t = _things[sender.identifier];
  [NSPasteboard.generalPasteboard clearContents];
  [NSPasteboard.generalPasteboard setString:t.simulator ? t.identifier : @(t.pid).description forType:NSPasteboardTypeString];
}
@end
