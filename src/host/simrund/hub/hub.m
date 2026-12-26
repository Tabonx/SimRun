#import "hub.h"
#import "actions.h"
#import "card.h"
#import "details.h"
#import "history.h"
#import "sidebar.h"
#import "running/running.h"
#import "window.h"

NSNotificationName const SRHubShowedCrash = @"SRHubShowedCrash";

@interface SRHubGrid : NSCollectionView
@property(copy) void (^command)(BOOL quit);
@property(copy) NSMenu * (^context)(NSIndexPath *);
@end
@implementation SRHubGrid
- (NSArray *)accessibilityChildren {
  NSMutableArray *children = [[super accessibilityChildren] mutableCopy] ?: [NSMutableArray array];
  for (NSIndexPath *path in [self indexPathsForVisibleSupplementaryElementsOfKind:NSCollectionElementKindSectionHeader]) {
    NSView *header = [self supplementaryViewForElementKind:NSCollectionElementKindSectionHeader atIndexPath:path];
    if (header && ![children containsObject:header]) {
      [children addObject:header];
    }
  }
  return children;
}
- (void)keyDown:(NSEvent *)event {
  unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
  BOOL quit = key == NSDeleteCharacter || key == NSDeleteFunctionKey;
  if (quit || key == NSCarriageReturnCharacter || key == NSEnterCharacter) {
    if (!event.isARepeat) {
      self.command(quit);
    }
    return;
  }
  [super keyDown:event];
}
- (void)delete:(id)sender {
  self.command(YES);
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
  NSIndexPath *path = [self indexPathForItemAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
  if (path && ![self.selectionIndexPaths containsObject:path]) {
    self.selectionIndexPaths = [NSSet setWithObject:path];
  }
  return path ? self.context(path) : nil;
}
@end

@interface SRHub () <NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate, NSCollectionViewDelegateFlowLayout, NSCollectionViewDataSource>
@end
@implementation SRHub {
  NSSplitViewController *_split;
  NSSplitViewItem *_inspector;
  SRRunSidebar *_sidebar;
  SRRunDetails *_details;
  SRHistory *_history;
  SRRunActions *_actions;
  SRHubGrid *_grid;
  NSStackView *_empty;
  NSProgressIndicator *_spinner;
  NSTextField *_emptyTitle, *_emptyText;
  NSButton *_start, *_review;
  NSMenuItem *_menu;
  NSSearchToolbarItem *_search;
  NSArray<NSString *> *_sections;
  NSDictionary<NSString *, NSArray<SRThing *> *> *_items, *_unused;
  NSDictionary<NSString *, SRThings *> *_trouble;
  NSArray<SRThing *> *_all;
  NSMutableSet *_expanded;
  BOOL _ready, _refreshing, _reloading, _reviewWhenReady;
  NSString *_showWhenRead;
}
+ (instancetype)shared {
  static SRHub *hub;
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
  _history = [SRHistory new];
  _expanded = [NSMutableSet set];
  __weak SRHub *weakSelf = self;
  watch.onChange = _history.onChange = ^{
    [weakSelf refreshSoon];
  };
  watch.wantsPicture = ^BOOL(SRThing *thing) {
    return [weakSelf visible:thing];
  };
  _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1180, 708)
                                        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
                                          backing:NSBackingStoreBuffered
                                            defer:YES];
  _window.title = @"All Runs";
  _window.releasedWhenClosed = NO;
  _window.delegate = self;
  _actions = [[SRRunActions alloc] initWithWatch:watch window:_window];
  _grid = [SRHubGrid new];
  NSCollectionViewFlowLayout *layout = [NSCollectionViewFlowLayout new];
  layout.itemSize = NSMakeSize(132, 228);
  layout.minimumInteritemSpacing = 16;
  layout.minimumLineSpacing = 6;
  _grid.collectionViewLayout = layout;
  _grid.backgroundColors = @[ NSColor.clearColor ];
  _grid.selectable = YES;
  _grid.allowsMultipleSelection = YES;
  _grid.accessibilityLabel = @"Runs and simulators";
  _grid.command = ^(BOOL quit) {
    [weakSelf command:quit];
  };
  _grid.context = ^NSMenu *(NSIndexPath *path) {
    return [weakSelf menuAt:path];
  };
  _grid.allowsEmptySelection = YES;
  [_grid registerClass:SRHubCard.class forItemWithIdentifier:@"run"];
  [_grid registerClass:SRHubHeader.class forSupplementaryViewOfKind:NSCollectionElementKindSectionHeader withIdentifier:@"line"];
  _grid.delegate = self;
  _grid.dataSource = self;
  NSScrollView *scroll = [NSScrollView new];
  scroll.documentView = _grid;
  scroll.hasVerticalScroller = YES;
  scroll.drawsBackground = NO;
  NSViewController *center = [NSViewController new];
  center.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 960, 708)];
  scroll.translatesAutoresizingMaskIntoConstraints = NO;
  [center.view addSubview:scroll];
  [NSLayoutConstraint activateConstraints:@[
    [scroll.leadingAnchor constraintEqualToAnchor:center.view.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:center.view.trailingAnchor],
    [scroll.topAnchor constraintEqualToAnchor:center.view.safeAreaLayoutGuide.topAnchor],
    [scroll.bottomAnchor constraintEqualToAnchor:center.view.bottomAnchor],
  ]];
  [self makeEmptyIn:center.view];
  _sidebar = [SRRunSidebar new];
  _sidebar.onSelect = ^{
    [weakSelf switchPage];
  };
  _details = [SRRunDetails new];
  _details.open = ^(SRThing *thing) {
    [weakSelf open:thing];
  };
  _details.quit = ^(NSArray *runs) {
    [weakSelf quit:runs];
  };
  _split = [NSSplitViewController new];
  NSSplitViewItem *side = [NSSplitViewItem sidebarWithViewController:_sidebar];
  side.minimumThickness = 220;
  side.maximumThickness = 340;
  side.canCollapse = YES;
  [_split addSplitViewItem:side];
  [_split addSplitViewItem:[NSSplitViewItem splitViewItemWithViewController:center]];
  _inspector = [NSSplitViewItem inspectorWithViewController:_details];
  _inspector.minimumThickness = 270;
  _inspector.maximumThickness = 270;
  _inspector.canCollapse = YES;
  _inspector.collapsed = YES;
  [_split addSplitViewItem:_inspector];
  _window.contentViewController = _split;
  [_split.splitView setPosition:220 ofDividerAtIndex:0];
  _split.splitView.autosaveName = @"RunColumns";
  _review = [NSButton buttonWithTitle:@"Review Unused…" target:self action:@selector(reviewUnused)];
  _review.bezelStyle = NSBezelStyleToolbar;
  NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:@"Runs"];
  toolbar.delegate = self;
  toolbar.displayMode = NSToolbarDisplayModeIconOnly;
  _window.toolbarStyle = NSWindowToolbarStyleUnified;
  _window.toolbar = toolbar;
  _window.minSize = NSMakeSize(840, 520);
  [_window setFrame:NSMakeRect(0, 0, 1180, 760) display:NO];
  [_window center];
  _window.frameAutosaveName = @"Overview";
  _window.initialFirstResponder = _grid;
  [self refresh];
  return self;
}
- (void)makeEmptyIn:(NSView *)content {
  _emptyTitle = [NSTextField labelWithString:@""];
  _emptyTitle.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
  _emptyText = [NSTextField wrappingLabelWithString:@""];
  _emptyText.textColor = NSColor.secondaryLabelColor;
  _emptyText.alignment = NSTextAlignmentCenter;
  _start = [NSButton buttonWithTitle:@"Run App…" target:nil action:@selector(runApp:)];
  _spinner = [NSProgressIndicator new];
  _spinner.style = NSProgressIndicatorStyleSpinning;
  _spinner.controlSize = NSControlSizeSmall;
  _empty = [NSStackView stackViewWithViews:@[ _spinner, _emptyTitle, _emptyText, _start ]];
  _empty.orientation = NSUserInterfaceLayoutOrientationVertical;
  _empty.translatesAutoresizingMaskIntoConstraints = NO;
  [content addSubview:_empty];
  [NSLayoutConstraint activateConstraints:@[
    [_empty.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
    [_empty.centerYAnchor constraintEqualToAnchor:content.safeAreaLayoutGuide.centerYAnchor],
    [_empty.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor
                                                 constant:-40],
    [_emptyText.widthAnchor constraintLessThanOrEqualToConstant:360],
  ]];
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
  return @[ NSToolbarToggleSidebarItemIdentifier, NSToolbarSidebarTrackingSeparatorItemIdentifier, NSToolbarFlexibleSpaceItemIdentifier, @"review", @"run", @"search", @"details" ];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
  return [self toolbarDefaultItemIdentifiers:toolbar];
}
- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)identifier willBeInsertedIntoToolbar:(BOOL)flag {
  if ([identifier isEqual:@"search"]) {
    _search = [[NSSearchToolbarItem alloc] initWithItemIdentifier:identifier];
    _search.searchField.placeholderString = @"Search";
    _search.searchField.delegate = self;
    _search.preferredWidthForSearchField = 180;
    [_search.searchField.widthAnchor constraintLessThanOrEqualToConstant:200].active = YES;
    return _search;
  }
  NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
  if ([identifier isEqual:@"review"]) {
    item.view = _review;
    item.label = @"Review Unused…";
    item.action = @selector(reviewUnused);
  } else if ([identifier isEqual:@"run"]) {
    NSButton *button = [NSButton buttonWithTitle:@"Run App…" image:[NSImage imageWithSystemSymbolName:@"play.fill" accessibilityDescription:nil] target:nil action:@selector(runApp:)];
    button.bezelStyle = NSBezelStyleToolbar;
    item.view = button;
    item.label = item.toolTip = button.title;
    item.action = button.action;
    return item;
  } else if ([identifier isEqual:@"details"]) {
    item.label = @"Toggle Inspector";
    item.image = [NSImage imageWithSystemSymbolName:@"sidebar.right" accessibilityDescription:item.label];
    item.action = @selector(toggleDetails:);
  } else {
    return nil;
  }
  item.target = self;
  item.toolTip = item.label;
  return item;
}

- (void)showInFront:(BOOL)front {
  if ((_window.visible || _window.miniaturized) && !front) {
    return;
  }
  _watch.watching = YES;
  [self refresh];
  SROpenWindow(_window, front);
}
- (void)windowDidChangeOcclusionState:(NSNotification *)n {
  _watch.watching = _window.visible && (_window.occlusionState & NSWindowOcclusionStateVisible);
}
- (void)windowWillClose:(NSNotification *)n {
  _watch.watching = NO;
  _grid.selectionIndexPaths = [NSSet set];
  _ready = NO;
  _reviewWhenReady = NO;
  _showWhenRead = nil;
  [_spinner stopAnimation:nil];
}
- (void)toggleDetails:(id)sender {
  _inspector.collapsed = !_inspector.collapsed;
  [self selectionChanged];
}
- (void)windowDidBecomeMain:(NSNotification *)note {
  if (_menu) {
    return;
  }
  NSMenu *commands = [[NSMenu alloc] initWithTitle:@"Runs"];
  [commands addItemWithTitle:@"Open" action:@selector(openSelection:) keyEquivalent:@""].target = self;
  [commands addItemWithTitle:@"Quit Selected Runs" action:@selector(quitSelection:) keyEquivalent:@""].target = self;
  [commands addItemWithTitle:@"Review Unused…" action:@selector(reviewUnused) keyEquivalent:@""].target = self;
  [commands addItem:NSMenuItem.separatorItem];
  [commands addItemWithTitle:@"Find…" action:@selector(findRun:) keyEquivalent:@"f"].target = self;
  NSMenuItem *details = [commands addItemWithTitle:@"Show Inspector" action:@selector(toggleDetails:) keyEquivalent:@"i"];
  details.target = self;
  details.keyEquivalentModifierMask = NSEventModifierFlagOption | NSEventModifierFlagCommand;
  NSMenu *bar = NSApp.mainMenu;
  NSInteger index = NSApp.windowsMenu ? [bar indexOfItemWithSubmenu:NSApp.windowsMenu] : -1;
  _menu = [bar insertItemWithTitle:commands.title action:nil keyEquivalent:@"" atIndex:index < 0 ? bar.numberOfItems : index];
  _menu.submenu = commands;
}
- (void)windowDidResignMain:(NSNotification *)note {
  if (_menu) {
    [_menu.menu removeItem:_menu];
    _menu = nil;
  }
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
  SEL action = item.action;
  if (action == @selector(reviewUnused)) {
    return _review.enabled;
  }
  if (action == @selector(openSelection:)) {
    SRThing *t = self.selection.count == 1 ? self.selection.firstObject : nil;
    item.title = t.state == SRThingEnded ? @"Show Details" : @"Open";
    return t.canOpen || t.state == SRThingEnded;
  }
  if (action == @selector(quitSelection:)) {
    return SRCanQuit(self.selection);
  }
  if (action == @selector(toggleDetails:)) {
    item.title = _inspector.collapsed ? @"Show Inspector" : @"Hide Inspector";
  }
  return YES;
}
- (void)openSelection:(id)sender {
  [self command:NO];
}
- (void)quitSelection:(id)sender {
  [self command:YES];
}
- (void)findRun:(id)sender {
  [_search beginSearchInteraction];
}
- (void)controlTextDidChange:(NSNotification *)note {
  [self refresh];
}
- (void)switchPage {
  _showWhenRead = nil;
  _grid.selectionIndexPaths = [NSSet set];
  [_grid scrollPoint:NSZeroPoint];
  [self refresh];
  [_window makeFirstResponder:_grid];
}
- (void)refreshSoon {
  if (_refreshing) {
    return;
  }
  _refreshing = YES;
  dispatch_async(dispatch_get_main_queue(), ^{
    self->_refreshing = NO;
    if (self->_watch.watching) {
      [self refresh];
    }
  });
}

- (void)refresh {
  NSMutableArray *running = [NSMutableArray array];
  NSMutableDictionary *trouble = [NSMutableDictionary dictionary];
  NSUInteger answered = 0, servers = 0;
  NSArray *groups = _watch.groups;
  for (SRThings *g in groups) {
    [running addObjectsFromArray:g.all];
    if (g.server) {
      servers++;
      answered += g.answered;
      if (!g.answers) {
        trouble[g.identifier] = g;
      }
    }
  }
  if (_watch.watching) {
    [_history update:groups];
  }
  _details.showsServer = servers > 1;
  _ready |= _watch.ready && _history.ended;
  BOOL ready = _ready;
  NSArray *unused = _watch.leftBehind;
  NSArray<SRThing *> *known = [running arrayByAddingObjectsFromArray:_history.ended ?: @[]];
  NSMutableSet *keys = [NSMutableSet setWithArray:[known valueForKey:@"checkoutKey"]];
  if ([_sidebar.selection containsString:@"\n"]) {
    [keys addObject:_sidebar.selection];
  }
  NSDictionary *names = SRCheckoutNames(keys);
  for (SRThing *t in known) {
    NSString *key = t.checkoutKey;
    t.checkoutFolder = [names[key] substringFromIndex:[key rangeOfString:@"\n"].location];
  }
  if (ready) {
    [_sidebar show:running names:names unused:unused.count ended:_history.ended.count];
  }
  NSString *page = _sidebar.selection ?: @"All Runs";
  BOOL ended = [page isEqual:@"Ended"], all = [page isEqual:@"All Runs"];
  NSString *search = _search.searchField.stringValue;
  _all = ended ? _history.ended : SRSortedRuns(running);
  NSMutableDictionary<NSString *, NSMutableArray *> *folded = [NSMutableDictionary dictionary];
  NSMutableSet *active = [NSMutableSet set];
  for (SRThing *t in running) {
    if (!t.leftBehind) {
      [active addObject:t.checkoutKey];
    }
  }
  NSMutableArray *grid = [NSMutableArray array], *simulators = [NSMutableArray array], *filtered = [NSMutableArray array];
  if (ready) {
    for (SRThing *t in _all) {
      if (![t matches:search] || !(all || ended || ([page isEqual:@"Unused"] ? t.leftBehind : !t.simulator && [page isEqual:t.checkoutKey]))) {
        continue;
      }
      [filtered addObject:t];
      if (t.simulator) {
        [simulators addObject:t];
      } else if (all && !search.length && t.leftBehind && ![active containsObject:t.checkoutKey]) {
        if (!folded[t.checkoutKey]) {
          folded[t.checkoutKey] = [NSMutableArray array];
        }
        [folded[t.checkoutKey] addObject:t];
      } else {
        [grid addObject:t];
      }
    }
  }
  NSMutableArray *sections = [NSMutableArray array];
  NSMutableDictionary *items = [NSMutableDictionary dictionary];
  if (ready && !ended) {
    for (NSString *key in [trouble.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
      if ((!all || search.length) && ![filtered firstObjectCommonWithArray:[trouble[key] all]]) {
        continue;
      }
      [sections addObject:key];
      items[key] = @[];
    }
  }
  if (grid.count) {
    [sections addObject:@"grid"];
    items[@"grid"] = grid;
  }
  for (NSString *key in [folded.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
    [sections addObject:key];
    items[key] = [_expanded containsObject:key] ? folded[key] : @[];
  }
  if (simulators.count) {
    [sections addObject:@"simulators"];
    items[@"simulators"] = simulators;
  }
  NSArray *selection = [self.selection valueForKey:@"identifier"];
  BOOL reload = ![_sections isEqual:sections] || ![_items isEqual:items];
  _unused = folded;
  _trouble = trouble;
  _items = items;
  _sections = sections;
  if (reload) {
    _reloading = YES;
    _grid.selectionIndexPaths = [NSSet set];
    [_grid reloadData];
    [self selectIdentifiers:selection];
    _reloading = NO;
  }
  for (NSIndexPath *path in _grid.indexPathsForVisibleItems) {
    [self fill:(SRHubCard *)[_grid itemAtIndexPath:path] at:path];
  }
  for (NSIndexPath *path in [_grid indexPathsForVisibleSupplementaryElementsOfKind:NSCollectionElementKindSectionHeader]) {
    [self fillHeader:(SRHubHeader *)[_grid supplementaryViewForElementKind:NSCollectionElementKindSectionHeader atIndexPath:path] at:path.section];
  }
  [self selectionChanged];
  _window.title = names[page] ?: page;
  NSString *title = SRCount(filtered.count - simulators.count, @"run");
  if (simulators.count) {
    title = [NSString stringWithFormat:@"%@ and %@", title, SRCount(simulators.count, @"simulator")];
  }
  _window.subtitle = !ready ? @"" : ended || !filtered.count ? title
                                                             : [NSString stringWithFormat:@"%@, %@", title, SRTotal(filtered)];
  _review.title = unused.count ? [NSString stringWithFormat:@"Review %lu Unused…", (unsigned long)unused.count] : @"Review Unused…";
  _review.enabled = ready && unused.count;
  _empty.hidden = sections.count > 0;
  _spinner.hidden = ready;
  if (ready || !_watch.watching) {
    [_spinner stopAnimation:nil];
  } else {
    [_spinner startAnimation:nil];
  }
  _emptyTitle.stringValue = !ready ? @"Looking for runs…" : search.length ? @"No matching runs"
                                                        : ended           ? @"No ended runs"
                                                        : all             ? @"Nothing is running"
                                                        : [page isEqual:@"Unused"] ? @"No unused runs"
                                                                                   : @"No runs in this checkout";
  _emptyText.stringValue = !ready && servers                ? [NSString stringWithFormat:@"%lu of %lu have answered", (unsigned long)answered, (unsigned long)servers]
                           : ready && all && !search.length ? @"Runs show up here by themselves, whoever starts them."
                                                            : @"";
  _start.hidden = !ready || !all || search.length;
  if (_reviewWhenReady && _watch.ready) {
    _reviewWhenReady = NO;
    [_actions review:unused];
  }
  for (SRThing *t in ready && _showWhenRead ? _history.ended : @[]) {
    if ([t.identifier isEqual:_showWhenRead]) {
      _showWhenRead = nil;
      [self open:t];
      [_grid scrollToItemsAtIndexPaths:_grid.selectionIndexPaths scrollPosition:NSCollectionViewScrollPositionCenteredVertically];
    }
  }
}
- (NSInteger)numberOfSectionsInCollectionView:(NSCollectionView *)grid {
  return _sections.count;
}
- (NSInteger)collectionView:(NSCollectionView *)grid numberOfItemsInSection:(NSInteger)section {
  return _items[_sections[section]].count;
}
- (NSEdgeInsets)collectionView:(NSCollectionView *)grid layout:(NSCollectionViewLayout *)layout insetForSectionAtIndex:(NSInteger)section {
  return _items[_sections[section]].count ? NSEdgeInsetsMake(12, 20, 12, 20) : NSEdgeInsetsMake(0, 0, 0, 0);
}
- (NSSize)collectionView:(NSCollectionView *)grid layout:(NSCollectionViewLayout *)layout referenceSizeForHeaderInSection:(NSInteger)section {
  NSString *key = _sections[section];
  return _trouble[key] || _unused[key] ? NSMakeSize(1, 40) : NSZeroSize;
}
- (NSView *)collectionView:(NSCollectionView *)grid viewForSupplementaryElementOfKind:(NSString *)kind atIndexPath:(NSIndexPath *)path {
  SRHubHeader *header = [grid makeSupplementaryViewOfKind:kind withIdentifier:@"line" forIndexPath:path];
  [self fillHeader:header at:path.section];
  return header;
}
- (void)fillHeader:(SRHubHeader *)header at:(NSInteger)section {
  if (!header || section >= (NSInteger)_sections.count) {
    return;
  }
  NSString *key = _sections[section];
  SRThings *g = _trouble[key];
  NSArray *runs = _unused[key];
  header.disclosure.hidden = g != nil;
  header.disclosure.state = [_expanded containsObject:key];
  header.disclosure.accessibilityLabel = [runs.firstObject checkout];
  header.disclosure.identifier = header.action.identifier = key;
  header.disclosure.target = header.action.target = self;
  header.disclosure.action = @selector(expand:);
  header.action.action = g ? @selector(forceServer:) : @selector(quitAll:);
  header.action.title = g ? @"Force Quit…" : @"Quit All";
  header.label.textColor = g ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
  if (g) {
    NSString *age = g.lastAnswer ? [NSString stringWithFormat:@" · Last seen %@ ago", SRDescribeDuration(-g.lastAnswer.timeIntervalSinceNow)] : @"";
    header.label.stringValue = [NSString stringWithFormat:@"Server %@ doesn’t answer%@", g.server[@"pid"], age];
  } else {
    header.label.stringValue = [NSString stringWithFormat:@"%@   %lu unused, %@", header.disclosure.accessibilityLabel, (unsigned long)runs.count, SRTotal(runs)];
  }
}
- (void)expand:(NSButton *)sender {
  if ([_expanded containsObject:sender.identifier]) {
    [_expanded removeObject:sender.identifier];
  } else {
    [_expanded addObject:sender.identifier];
  }
  [self refresh];
}
- (void)quitAll:(NSButton *)sender {
  [_actions quitUnused:_unused[sender.identifier]];
}
- (void)forceServer:(NSButton *)sender {
  [_actions forceServer:_trouble[sender.identifier]];
}
- (void)reviewUnused {
  [self showInFront:YES];
  _reviewWhenReady = YES;
  [self refresh];
}
- (void)showEnded:(NSString *)launchID {
  [self showInFront:YES];
  _search.searchField.stringValue = @"";
  [_sidebar select:@"Ended"];
  _showWhenRead = launchID;
  [self refresh];
}
- (SRThing *)at:(NSIndexPath *)path {
  if (!path || path.section >= (NSInteger)_sections.count) {
    return nil;
  }
  NSArray *items = _items[_sections[path.section]];
  return path.item < (NSInteger)items.count ? items[path.item] : nil;
}
- (NSCollectionViewItem *)collectionView:(NSCollectionView *)grid itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path {
  SRHubCard *card = [grid makeItemWithIdentifier:@"run" forIndexPath:path];
  [self fill:card at:path];
  return card;
}
- (void)fill:(SRHubCard *)card at:(NSIndexPath *)path {
  SRThing *t = [self at:path];
  if (t && card) {
    __weak SRHub *weakSelf = self;
    [card show:t
        among:_all
        select:^{
          [weakSelf selectIdentifiers:@[ t.identifier ]];
          [weakSelf selectionChanged];
        }
        open:^{
          [weakSelf open:t];
        }
        quit:^{
          [weakSelf quit:@[ t ]];
        }];
  }
}
- (BOOL)visible:(SRThing *)thing {
  for (NSIndexPath *path in _grid.indexPathsForVisibleItems) {
    if ([self at:path] == thing && NSIntersectsRect([_grid itemAtIndexPath:path].view.frame, _grid.visibleRect)) {
      return YES;
    }
  }
  return NO;
}
- (void)selectIdentifiers:(NSArray *)identifiers {
  NSMutableSet *paths = [NSMutableSet set];
  NSInteger section = 0;
  for (NSString *key in _sections) {
    NSInteger item = 0;
    for (SRThing *t in _items[key]) {
      if ([identifiers containsObject:t.identifier]) {
        [paths addObject:[NSIndexPath indexPathForItem:item inSection:section]];
      }
      item++;
    }
    section++;
  }
  _grid.selectionIndexPaths = paths;
}
- (NSArray<SRThing *> *)selection {
  NSMutableArray *selected = [NSMutableArray array];
  for (NSIndexPath *path in _grid.selectionIndexPaths) {
    SRThing *t = [self at:path];
    if (t) {
      [selected addObject:t];
    }
  }
  return selected;
}
- (void)collectionView:(NSCollectionView *)grid didSelectItemsAtIndexPaths:(NSSet *)paths {
  [self selectionChanged];
}
- (void)collectionView:(NSCollectionView *)grid didDeselectItemsAtIndexPaths:(NSSet *)paths {
  [self selectionChanged];
}
- (void)selectionChanged {
  if (_reloading || _inspector.collapsed) {
    return;
  }
  NSArray<SRThing *> *runs = self.selection;
  [_details show:runs];
  if (runs.count == 1 && runs[0].state == SRThingEnded && [runs[0].info[@"crashed"] boolValue]) {
    [NSNotificationCenter.defaultCenter postNotificationName:SRHubShowedCrash object:runs[0].identifier];
  }
}
- (void)open:(SRThing *)thing {
  if (thing.state == SRThingEnded) {
    [self selectIdentifiers:@[ thing.identifier ]];
    _inspector.collapsed = NO;
    [self selectionChanged];
  } else {
    [_watch open:thing];
  }
}
- (void)quit:(NSArray *)runs {
  if (SRCanQuit(runs)) {
    [_actions quit:runs];
  }
}
- (void)command:(BOOL)quit {
  NSArray *runs = self.selection;
  if (quit) {
    [self quit:runs];
  } else if (runs.count == 1) {
    [self open:runs.firstObject];
  }
}
- (NSMenu *)menuAt:(NSIndexPath *)path {
  SRThing *t = [self at:path];
  NSMenu *menu = [NSMenu new];
  menu.autoenablesItems = NO;
  NSArray *runs = self.selection;
  if (runs.count == 1 && (t.canOpen || t.state == SRThingEnded)) {
    NSMenuItem *item = [menu addItemWithTitle:t.canOpen ? @"Open" : @"Show Details" action:@selector(openItem:) keyEquivalent:@""];
    item.target = self;
    item.representedObject = t;
  }
  if (SRCanQuit(runs)) {
    NSMenuItem *item = [menu addItemWithTitle:SRQuitLabel(runs) action:@selector(quitItems:) keyEquivalent:@""];
    item.target = self;
    item.representedObject = runs;
  }
  return menu;
}
- (void)openItem:(NSMenuItem *)item {
  [self open:item.representedObject];
}
- (void)quitItems:(NSMenuItem *)item {
  [self quit:item.representedObject];
}
@end
