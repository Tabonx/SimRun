#import "sidebar.h"

@interface SRRunSidebar () <NSOutlineViewDelegate, NSOutlineViewDataSource>
@end

@implementation SRRunSidebar {
  NSOutlineView *_list;
  NSArray<NSString *> *_rows;
  NSDictionary *_counts, *_names;
  BOOL _updating;
}
- (void)loadView {
  _list = [NSOutlineView new];
  _list.headerView = nil;
  _list.floatsGroupRows = NO;
  _list.style = NSTableViewStyleSourceList;
  _list.rowHeight = 26;
  _list.indentationPerLevel = 0;
  _list.allowsEmptySelection = NO;
  _list.accessibilityLabel = @"Runs";
  NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"Runs"];
  column.minWidth = 100;
  [_list addTableColumn:column];
  _list.outlineTableColumn = column;
  _list.delegate = self;
  _list.dataSource = self;
  NSScrollView *scroll = [NSScrollView new];
  scroll.hasVerticalScroller = YES;
  scroll.drawsBackground = NO;
  scroll.documentView = _list;
  self.view = scroll;
  _selection = [NSUserDefaults.standardUserDefaults stringForKey:@"RunSidebar"] ?: @"All Runs";
}
- (void)select:(NSString *)page {
  _selection = page;
  _counts = nil;
  self.onSelect();
}
- (void)show:(NSArray<SRThing *> *)runs names:(NSDictionary<NSString *, NSString *> *)names unused:(NSUInteger)unused ended:(NSUInteger)ended {
  NSMutableDictionary *counts = [NSMutableDictionary dictionary];
  NSUInteger total = 0;
  for (SRThing *t in runs) {
    if (!t.simulator) {
      counts[t.checkoutKey] = @([counts[t.checkoutKey] unsignedIntegerValue] + 1);
      total++;
    }
  }
  if ([_selection containsString:@"\n"] && !counts[_selection]) {
    counts[_selection] = @0;
  }
  NSMutableArray *rows = [@[ @"All Runs", @"Unused", @"Ended" ] mutableCopy];
  if (counts.count) {
    [rows addObject:@"Checkouts"];
    [rows addObjectsFromArray:[counts.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]];
  }
  [counts addEntriesFromDictionary:@{@"All Runs" : @(total), @"Unused" : @(unused), @"Ended" : @(ended)}];
  if ([_counts isEqual:counts] && [_names isEqual:names]) {
    return;
  }
  _counts = counts;
  _names = names;
  _rows = rows;
  if (!counts[_selection]) {
    _selection = @"All Runs";
  }
  _updating = YES;
  [_list reloadData];
  [_list selectRowIndexes:[NSIndexSet indexSetWithIndex:[_rows indexOfObject:_selection]] byExtendingSelection:NO];
  _updating = NO;
}
- (NSInteger)outlineView:(NSOutlineView *)outline numberOfChildrenOfItem:(id)item {
  return item ? 0 : _rows.count;
}
- (id)outlineView:(NSOutlineView *)outline child:(NSInteger)index ofItem:(id)item {
  return _rows[index];
}
- (BOOL)outlineView:(NSOutlineView *)outline isItemExpandable:(id)item {
  return NO;
}
- (BOOL)outlineView:(NSOutlineView *)outline isGroupItem:(id)item {
  return [item isEqual:@"Checkouts"];
}
- (BOOL)outlineView:(NSOutlineView *)outline shouldSelectItem:(id)item {
  return ![self outlineView:outline isGroupItem:item];
}
- (NSView *)outlineView:(NSOutlineView *)outline viewForTableColumn:(NSTableColumn *)column item:(NSString *)item {
  NSTextField *label = [NSTextField labelWithString:_names[item] ?: item];
  label.font = [NSFont systemFontOfSize:13];
  label.lineBreakMode = NSLineBreakByTruncatingMiddle;
  if ([self outlineView:outline isGroupItem:item]) {
    label.font = [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold];
    label.textColor = NSColor.secondaryLabelColor;
    return label;
  }
  NSString *symbol = @{@"All Runs" : @"square.grid.2x2", @"Unused" : @"moon.zzz", @"Ended" : @"clock.arrow.circlepath"}[item] ?: @"arrow.triangle.branch";
  NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]];
  [icon.widthAnchor constraintEqualToConstant:18].active = YES;
  NSTextField *count = [NSTextField labelWithString:[_counts[item] stringValue]];
  count.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
  count.textColor = NSColor.secondaryLabelColor;
  [label setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  [label setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView *row = [NSStackView stackViewWithViews:@[ icon, label, count ]];
  row.toolTip = item;
  return row;
}
- (void)outlineViewSelectionDidChange:(NSNotification *)note {
  if (!_updating && _list.selectedRow >= 0) {
    _selection = [_list itemAtRow:_list.selectedRow];
    [NSUserDefaults.standardUserDefaults setObject:_selection forKey:@"RunSidebar"];
    self.onSelect();
  }
}
@end
