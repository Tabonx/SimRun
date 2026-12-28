#import "hub.h"
#import "actions.h"
#import "apppage.h"
#import "card.h"
#import "details.h"
#import "history.h"
#import "sidebar.h"
#import "interface/interface.h"
#import "run/chooser.h"
#import "run/sheet.h"
#import "running/running.h"
#import "window.h"
#import "SimRun-Swift.h"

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
- (void)setFrameSize:(NSSize)size {
  if (size.width != NSWidth(self.frame)) {
    [self.collectionViewLayout invalidateLayout];
  }
  [super setFrameSize:size];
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
  SRHubPage *_page;
  SRApps *_apps;
  SRAppPage *_appPage;
  SRRunChooser *_chooser;
  SRApp *_app;                                   // whose page it is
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
  _apps = [SRApps new];
  watch.onChange = _history.onChange = _apps.onChange = ^{
    [weakSelf refreshSoon];
  };
  _chooser = [[SRRunChooser alloc] initWithApps:_apps
                                         choose:^(SRBuild *build, BOOL with) {
                                           [weakSelf choose:build with:with];
                                         }];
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
  [_window registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
  _actions = [[SRRunActions alloc] initWithWatch:watch window:_window];
  _appPage = [[SRAppPage alloc] initWithWindow:_window];
  _appPage.onChange = ^{
    [weakSelf refreshSoon];
  };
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
  [_grid registerClass:SRPageLine.class forItemWithIdentifier:@"line"];
  [_grid registerClass:SRHubHeaderView.class forSupplementaryViewOfKind:NSCollectionElementKindSectionHeader withIdentifier:@"line"];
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
  return [[self toolbarDefaultItemIdentifiers:toolbar] arrayByAddingObjectsFromArray:@[ @"app", @"with" ]];
}
- (void)arrangeToolbar {
  NSToolbar *toolbar = _window.toolbar;
  NSArray *shown = _app ? @[ @"app", @"with" ] : @[ @"review", @"run" ];
  for (NSInteger n = 0; n < (NSInteger)toolbar.items.count; n++) {
    NSString *item = toolbar.items[n].itemIdentifier;
    if ([@[ @"review", @"run", @"app", @"with" ] containsObject:item] && ![shown containsObject:item]) {
      [toolbar removeItemAtIndex:n];
      [toolbar insertItemWithItemIdentifier:shown[[@[ @"run", @"with" ] containsObject:item]] atIndex:n];
    }
  }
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
  if ([identifier isEqual:@"app"] || [identifier isEqual:@"with"]) {
    BOOL runs = [identifier isEqual:@"app"];
    NSButton *button = [NSButton buttonWithTitle:runs ? @"Run" : @"Run With…" target:self action:runs ? @selector(runNewest:) : @selector(runNewestWith:)];
    button.bezelStyle = NSBezelStyleToolbar;
    if (runs) {
      button.image = [NSImage imageWithSystemSymbolName:@"play.fill" accessibilityDescription:nil];
      button.imagePosition = NSImageLeading;
    }
    item.view = button;
    item.label = item.toolTip = button.title;
    item.target = self;
    item.action = button.action;
    item.autovalidates = NO;
    return item;
  }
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
  NSUInteger servers = 0;
  NSArray *groups = _watch.groups;
  for (SRThings *g in groups) {
    [running addObjectsFromArray:g.all];
    servers += g.server != nil;
  }
  if (_watch.watching) {
    [_history update:groups];
    [_apps lookBeside:_history.folders];
  }
  [_chooser refresh];
  _details.showsServer = servers > 1;
  _ready |= _watch.ready && _history.ended && _apps.all;
  BOOL ready = _ready;
  NSArray<SRThing *> *known = [running arrayByAddingObjectsFromArray:_history.ended ?: @[]];
  NSDictionary *names = SRNameCheckouts(known, [_sidebar.selection containsString:@"\n"] ? _sidebar.selection : nil);
  NSArray<SRApp *> *apps = [self appsWith:running];
  if (ready && _apps.all) {
    [_sidebar show:running names:names apps:apps unused:_watch.leftBehind.count ended:_history.ended.count];
  }
  NSString *page = _sidebar.selection ?: @"All Runs";
  SRApp *app = nil;
  for (SRApp *a in apps) {
    app = [page isEqual:SRAppPageKey(a)] ? a : app;
  }
  BOOL turned = (app != nil) != (_app != nil);
  _app = app;
  if (turned) {
    [self arrangeToolbar];
  }
  SRHubInput *input = [SRHubInput new];
  if (app) {
    [_appPage show:app];
    input.appSentence = _appPage.sentence;
    input.appSections = _appPage.sections;
    input.appRows = _appPage.rows;
  }
  input.app = app;
  input.groups = groups;
  input.ended = _history.ended ?: @[];
  input.ready = ready;
  input.noRuntime = _apps.noRuntime;
  input.page = page;
  input.names = names;
  input.search = _search.searchField.stringValue ?: @"";
  input.expanded = _expanded;
  [self show:[[SRHubPage alloc] init:input]];
  if (_reviewWhenReady && _watch.ready) {
    _reviewWhenReady = NO;
    [_actions review:_watch.leftBehind];
  }
  for (SRThing *t in ready && _showWhenRead ? _history.ended : @[]) {
    if ([t.identifier isEqual:_showWhenRead]) {
      _showWhenRead = nil;
      [self open:t];
      [_grid scrollToItemsAtIndexPaths:_grid.selectionIndexPaths scrollPosition:NSCollectionViewScrollPositionCenteredVertically];
    }
  }
}
- (void)show:(SRHubPage *)page {
  NSArray *selection = [self.selection valueForKey:@"identifier"];
  BOOL reload = ![[_page.sections valueForKey:@"key"] isEqual:[page.sections valueForKey:@"key"]] || ![[_page.sections valueForKey:@"items"] isEqual:[page.sections valueForKey:@"items"]];
  _page = page;
  if (reload) {
    _reloading = YES;
    _grid.selectionIndexPaths = [NSSet set];
    [_grid reloadData];
    [self selectIdentifiers:selection];
    _reloading = NO;
  }
  for (NSIndexPath *path in _grid.indexPathsForVisibleItems) {
    [self fill:[_grid itemAtIndexPath:path] at:path];
  }
  for (NSIndexPath *path in [_grid indexPathsForVisibleSupplementaryElementsOfKind:NSCollectionElementKindSectionHeader]) {
    [self fillHeader:(SRHubHeaderView *)[_grid supplementaryViewForElementKind:NSCollectionElementKindSectionHeader atIndexPath:path] at:path.section];
  }
  [self selectionChanged];
  _window.title = page.title;
  _window.subtitle = page.subtitle;
  _review.title = page.reviewTitle;
  _review.enabled = page.canReview;
  for (NSToolbarItem *item in _window.toolbar.items) {
    if ([@[ @"app", @"with" ] containsObject:item.itemIdentifier]) {
      item.enabled = ((NSControl *)item.view).enabled = page.canRunApp;
    }
  }
  _empty.hidden = !page.empty;
  _spinner.hidden = _ready;
  if (_ready || !_watch.watching) {
    [_spinner stopAnimation:nil];
  } else {
    [_spinner startAnimation:nil];
  }
  _emptyTitle.stringValue = page.empty.title ?: @"";
  _emptyText.stringValue = page.empty.text ?: @"";
  _start.hidden = !page.empty.offersRun && !page.empty.offersXcode;
  _start.title = page.empty.offersXcode ? @"Open Xcode" : @"Run App…";
  _start.action = page.empty.offersXcode ? @selector(openXcode:) : @selector(runApp:);
}
- (NSArray<SRApp *> *)appsWith:(NSArray<SRThing *> *)running {
  NSMutableArray<SRApp *> *apps = [_apps.all ?: @[] mutableCopy];
  NSMutableSet *known = [NSMutableSet setWithArray:[apps valueForKey:@"identifier"]];
  for (SRThing *t in running) {
    NSString *identifier = t.simulator ? nil : t.appIdentifier;
    if (identifier && ![known containsObject:identifier]) {
      [known addObject:identifier];
      [apps addObject:[SRApp appNamed:t.name identifier:identifier]];
    }
  }
  return apps;
}
- (NSInteger)numberOfSectionsInCollectionView:(NSCollectionView *)grid {
  return _page.sections.count;
}
- (NSInteger)collectionView:(NSCollectionView *)grid numberOfItemsInSection:(NSInteger)section {
  return _page.sections[section].items.count;
}
- (NSEdgeInsets)collectionView:(NSCollectionView *)grid layout:(NSCollectionViewLayout *)layout insetForSectionAtIndex:(NSInteger)section {
  NSArray *items = _page.sections[section].items;
  return [items.firstObject isKindOfClass:SRPageRow.class] ? NSEdgeInsetsMake(0, 20, 8, 20) : items.count ? NSEdgeInsetsMake(12, 20, 12, 20) : NSEdgeInsetsMake(0, 0, 0, 0);
}
- (NSSize)collectionView:(NSCollectionView *)grid layout:(NSCollectionViewFlowLayout *)layout sizeForItemAtIndexPath:(NSIndexPath *)path {
  return [self rowAt:path] ? NSMakeSize(MAX(200, NSWidth(grid.bounds) - 40), 38) : layout.itemSize;
}
- (CGFloat)collectionView:(NSCollectionView *)grid layout:(NSCollectionViewFlowLayout *)layout minimumLineSpacingForSectionAtIndex:(NSInteger)section {
  return [_page.sections[section].items.firstObject isKindOfClass:SRPageRow.class] ? 0 : layout.minimumLineSpacing;
}
- (NSSize)collectionView:(NSCollectionView *)grid layout:(NSCollectionViewLayout *)layout referenceSizeForHeaderInSection:(NSInteger)section {
  SRHubSection *shown = _page.sections[section];
  return !shown.header ? NSZeroSize : shown.header.action ? NSMakeSize(1, 40) : NSMakeSize(1, 32);
}
- (NSView *)collectionView:(NSCollectionView *)grid viewForSupplementaryElementOfKind:(NSString *)kind atIndexPath:(NSIndexPath *)path {
  SRHubHeaderView *header = [grid makeSupplementaryViewOfKind:kind withIdentifier:@"line" forIndexPath:path];
  [self fillHeader:header at:path.section];
  return header;
}
- (void)fillHeader:(SRHubHeaderView *)header at:(NSInteger)section {
  if (!header || section >= (NSInteger)_page.sections.count) {
    return;
  }
  SRHubSection *shown = _page.sections[section];
  [header head:shown.header.isHeading];
  header.label.stringValue = shown.header.text ?: @"";
  header.label.textColor = shown.silent ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
  header.action.hidden = !shown.header.action;
  header.action.title = shown.header.action ?: @"";
  header.action.target = self;
  header.action.action = shown.silent ? @selector(forceServer:) : @selector(quitAll:);
  header.disclosure.hidden = !shown.folded;
  header.disclosure.state = [_expanded containsObject:shown.key];
  header.disclosure.accessibilityLabel = shown.folded.firstObject.checkout;
  header.disclosure.identifier = header.action.identifier = shown.key;
  header.disclosure.target = self;
  header.disclosure.action = @selector(expand:);
}
- (SRHubSection *)sectionOf:(NSButton *)sender {
  for (SRHubSection *section in _page.sections) {
    if ([section.key isEqual:sender.identifier]) {
      return section;
    }
  }
  return nil;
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
  [_actions quitUnused:[self sectionOf:sender].folded];
}
- (void)forceServer:(NSButton *)sender {
  [_actions forceServer:[self sectionOf:sender].silent];
}
- (void)reviewUnused {
  [self showInFront:YES];
  _reviewWhenReady = YES;
  [self refresh];
}
// ---------------------------------------------------------------- running an app
- (void)chooseApp {
  [self showInFront:YES];
  [_chooser showOn:_window];
}
- (void)choose:(SRBuild *)build with:(BOOL)with {
  SRRun *run = [SRRun runOf:build];
  if (with) {
    [self runWith:run];
  } else {
    [run start];
  }
}
- (void)runWith:(SRRun *)run {
  BOOL here = !run.replaces && _window.visible && !_window.miniaturized && !_window.attachedSheet;
  if (here) {
    [self showInFront:YES];
  }
  [SRRunSheet showFor:run builds:[_apps appWithIdentifier:run.build.identifier].builds on:here ? _window : nil then:nil];
}
- (void)runNewest:(id)sender {
  [self choose:_app.builds.firstObject with:NO];
}
- (void)runNewestWith:(id)sender {
  [self choose:_app.builds.firstObject with:YES];
}
static NSArray<NSString *> *AppsIn(id<NSDraggingInfo> drag) {
  NSArray *urls = [drag.draggingPasteboard readObjectsForClasses:@[ NSURL.class ] options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
  return [[urls valueForKey:@"path"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"pathExtension == 'app'"]];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)drag {
  return !_window.attachedSheet && AppsIn(drag).count ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)drag {
  NSArray *apps = AppsIn(drag);
  dispatch_async(dispatch_get_main_queue(), ^{
    [SRInterface.shared runFiles:apps];
  });
  return apps.count > 0;
}

- (void)showEnded:(NSString *)launchID {
  [self showInFront:YES];
  _search.searchField.stringValue = @"";
  [_sidebar select:@"Ended"];
  _showWhenRead = launchID;
  [self refresh];
}
- (id)itemAt:(NSIndexPath *)path of:(Class)kind {
  NSArray *items = path && path.section < (NSInteger)_page.sections.count ? _page.sections[path.section].items : nil;
  id item = path.item < (NSInteger)items.count ? items[path.item] : nil;
  return [item isKindOfClass:kind] ? item : nil;
}
- (SRThing *)at:(NSIndexPath *)path {
  return [self itemAt:path of:SRThing.class];
}
- (SRPageRow *)rowAt:(NSIndexPath *)path {
  return [self itemAt:path of:SRPageRow.class];
}
- (NSCollectionViewItem *)collectionView:(NSCollectionView *)grid itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path {
  NSCollectionViewItem *item = [grid makeItemWithIdentifier:[self rowAt:path] ? @"line" : @"run" forIndexPath:path];
  [self fill:item at:path];
  return item;
}
- (NSSet *)collectionView:(NSCollectionView *)grid shouldSelectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)paths {
  return [paths objectsPassingTest:^BOOL(NSIndexPath *path, BOOL *stop) {
    return [self at:path] != nil;
  }];
}
- (void)fill:(NSCollectionViewItem *)item at:(NSIndexPath *)path {
  SRPageRow *row = [self rowAt:path];
  if (row) {
    [(SRPageLine *)item show:row];
    return;
  }
  SRHubCard *card = (SRHubCard *)item;
  SRThing *t = [self at:path];
  if (t && card) {
    __weak SRHub *weakSelf = self;
    [card show:t
        among:_page.among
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
  for (SRHubSection *shown in _page.sections) {
    NSInteger item = 0;
    for (SRThing *t in shown.items) {
      if ([t isKindOfClass:SRThing.class] && [identifiers containsObject:t.identifier]) {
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
