// chooser.m — see chooser.h.
#import "chooser.h"
#import "interface/interface.h"
#import "session/stateview.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface SRRunChooser () <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@end
@implementation SRRunChooser {
  SRApps *_apps;
  void (^_choose)(SRBuild *, BOOL);
  NSWindow *_window;
  NSSearchField *_search;
  NSTableView *_table;
  NSTextField *_none;
  NSButton *_run, *_with;
  NSArray<SRBuild *> *_shown;
}
- (instancetype)initWithApps:(SRApps *)apps choose:(void (^)(SRBuild *, BOOL))choose {
  if (!(self = [super init])) {
    return nil;
  }
  _apps = apps;
  _choose = [choose copy];
  __weak SRRunChooser *me = self;
  _search = [NSSearchField new];
  _search.placeholderString = @"App or checkout";
  _search.delegate = self;
  _table = [NSTableView new];
  _table.headerView = nil;
  _table.rowHeight = 40;
  _table.style = NSTableViewStyleInset;
  _table.accessibilityLabel = @"Builds";
  NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"build"];
  column.width = 440;
  [_table addTableColumn:column];
  _table.dataSource = self;
  _table.delegate = self;
  _table.target = self;
  _table.doubleAction = @selector(run:);
  NSScrollView *scroll = [NSScrollView new];
  scroll.documentView = _table;
  scroll.hasVerticalScroller = YES;
  scroll.borderType = NSBezelBorder;
  _none = [NSTextField wrappingLabelWithString:@""];
  _none.textColor = NSColor.secondaryLabelColor;
  _none.alignment = NSTextAlignmentCenter;
  _none.translatesAutoresizingMaskIntoConstraints = NO;
  _run = [NSButton buttonWithTitle:@"Run" target:self action:@selector(run:)];
  _run.keyEquivalent = @"\r";
  _with = [NSButton buttonWithTitle:@"Run With…" target:self action:@selector(runWith:)];
  NSButton *cancel = SRBlockButton(@"Cancel", ^{
    [me close];
  });
  cancel.keyEquivalent = @"\e";
  NSStackView *buttons = [NSStackView new];
  [buttons addView:[NSButton buttonWithTitle:@"Choose Other…" target:self action:@selector(chooseOther:)] inGravity:NSStackViewGravityLeading];
  for (NSButton *button in @[ cancel, _with, _run ]) {
    [buttons addView:button inGravity:NSStackViewGravityTrailing];
  }
  NSStackView *all = [NSStackView stackViewWithViews:@[ _search, scroll, buttons ]];
  all.orientation = NSUserInterfaceLayoutOrientationVertical;
  all.edgeInsets = NSEdgeInsetsMake(20, 20, 20, 20);
  all.spacing = 12;
  [all addSubview:_none];
  [NSLayoutConstraint activateConstraints:@[
    [scroll.widthAnchor constraintEqualToConstant:480], [scroll.heightAnchor constraintEqualToConstant:260],
    [_search.widthAnchor constraintEqualToConstant:480], [buttons.widthAnchor constraintEqualToConstant:480],
    [_none.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor], [_none.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
    [_none.widthAnchor constraintEqualToConstant:360],
  ]];
  _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 380) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
  _window.title = @"Run App";
  _window.preventsApplicationTerminationWhenModal = NO;
  _window.releasedWhenClosed = NO;
  _window.contentView = all;
  _window.initialFirstResponder = _search;
  return self;
}
- (void)showOn:(NSWindow *)window {
  if (window.attachedSheet) {
    return;
  }
  _search.stringValue = @"";
  [self refresh];
  [_window setContentSize:_window.contentView.fittingSize];
  [window beginSheet:_window completionHandler:nil];
  [_window makeFirstResponder:_search];
}
- (void)close {
  [_window.sheetParent endSheet:_window];
  [_window orderOut:nil];
}

- (void)refresh {
  SRBuild *selected = self.selected;
  NSString *search = _search.stringValue;
  NSMutableArray *shown = [NSMutableArray array];
  for (SRApp *app in _apps.all) {
    for (SRBuild *b in app.builds) {
      NSString *text = [NSString stringWithFormat:@"%@ %@ %@", b.name, b.place, b.identifier];
      if (!search.length || [text localizedCaseInsensitiveContainsString:search]) {
        [shown addObject:b];
      }
    }
  }
  if (search.length) {   // a match in the name before one in the checkout or bundle ID
    NSPredicate *named = [NSPredicate predicateWithFormat:@"name CONTAINS[cd] %@", search];
    NSArray *first = [shown filteredArrayUsingPredicate:named];
    [shown removeObjectsInArray:first];
    [shown insertObjects:first atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, first.count)]];
  }
  if (![_shown isEqual:shown]) {
    _shown = shown;
    [_table reloadData];
  }
  NSUInteger row = selected ? [_shown indexOfObject:selected] : NSNotFound;
  [self select:row == NSNotFound ? 0 : (NSInteger)row];
  _none.stringValue = _shown.count ? @"" : !_apps.all ? @"Looking for builds…" : search.length ? @"No matching build" : @"No builds yet. Build an app for the iOS Simulator in Xcode, or choose an .app.";
}
- (SRBuild *)selected {
  NSInteger row = _table.selectedRow;
  return row >= 0 && row < (NSInteger)_shown.count ? _shown[(NSUInteger)row] : nil;
}
- (void)select:(NSInteger)row {
  row = MIN(MAX(row, 0), (NSInteger)_shown.count - 1);
  if (row >= 0) {
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
    [_table scrollRowToVisible:row];
  }
  _run.enabled = _with.enabled = row >= 0;
}
- (void)controlTextDidChange:(NSNotification *)n {
  [_table deselectAll:nil];
  [self refresh];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)command {
  if (command == @selector(moveDown:) || command == @selector(moveUp:)) {
    [self select:_table.selectedRow + (command == @selector(moveDown:) ? 1 : -1)];
    return YES;
  }
  if (command == @selector(cancelOperation:)) {
    [self close];
    return YES;
  }
  if (command == @selector(insertNewline:)) {
    [self choose:NO];
    return YES;
  }
  return NO;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
  return (NSInteger)_shown.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
  SRBuild *b = _shown[(NSUInteger)row];
  NSImageView *icon = [NSImageView imageViewWithImage:b.app.icon];
  [icon.widthAnchor constraintEqualToConstant:28].active = [icon.heightAnchor constraintEqualToConstant:28].active = YES;
  NSTextField *name = [NSTextField labelWithString:b.name];
  NSString *more = b.configuration ? [NSString stringWithFormat:@"%@ · %@", SRDescribeDate(b.built), b.configuration] : SRDescribeDate(b.built);
  NSTextField *place = [NSTextField labelWithString:[NSString stringWithFormat:@"%@ · %@", b.place, more]];
  place.font = [NSFont systemFontOfSize:11];
  place.textColor = NSColor.secondaryLabelColor;
  for (NSTextField *l in @[ name, place ]) {
    l.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [l setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  }
  NSStackView *lines = [NSStackView stackViewWithViews:@[ name, place ]];
  lines.orientation = NSUserInterfaceLayoutOrientationVertical;
  lines.alignment = NSLayoutAttributeLeading;
  lines.spacing = 1;
  NSStackView *cell = [NSStackView stackViewWithViews:@[ icon, lines ]];
  cell.toolTip = b.path;
  return cell;
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
  _run.enabled = _with.enabled = self.selected != nil;
}

- (void)run:(id)sender {
  [self choose:NO];
}
- (void)runWith:(id)sender {
  [self choose:YES];
}
- (void)choose:(BOOL)with {
  SRBuild *b = self.selected;
  if (b) {
    [self close];
    _choose(b, with);
  }
}
- (void)chooseOther:(id)sender {
  NSOpenPanel *panel = [NSOpenPanel openPanel];
  panel.allowedContentTypes = @[ UTTypeApplicationBundle ];
  panel.message = @"Choose an app built for the iOS or watchOS Simulator, or for a device.";
  [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
    NSString *path = panel.URL.path;
    if (response != NSModalResponseOK || !path) {
      return;
    }
    [panel orderOut:nil];
    NSString *problem = [SRAppInfo problemWithAppAtPath:path];
    if (problem) {
      [SRAlert([NSString stringWithFormat:@"%@ can’t run", path.lastPathComponent], problem) beginSheetModalForWindow:self->_window completionHandler:nil];
      return;
    }
    [self close];
    self->_choose([SRBuild buildAtPath:path], NO);
  }];
}
@end
