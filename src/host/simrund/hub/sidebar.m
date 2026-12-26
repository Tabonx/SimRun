#import "sidebar.h"

static const NSUInteger kMostApps = 8;
static NSString *const kMore = @"more apps";

NSString *SRAppPageKey(SRApp *app) {
  return [@"app:" stringByAppendingString:app.identifier];
}

@interface SRRunSidebar () <NSOutlineViewDelegate, NSOutlineViewDataSource>
@end

@implementation SRRunSidebar {
  NSOutlineView *_list;
  NSArray<NSString *> *_rows;
  NSDictionary *_counts, *_names;
  NSArray<SRApp *> *_apps;
  BOOL _updating, _allApps;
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
- (void)show:(NSArray<SRThing *> *)runs names:(NSDictionary<NSString *, NSString *> *)names apps:(NSArray<SRApp *> *)apps unused:(NSUInteger)unused ended:(NSUInteger)ended {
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
  NSMutableDictionary *titles = [names mutableCopy];
  if (apps.count) {
    [rows addObject:@"Apps"];
    [rows addObjectsFromArray:[self rowsOf:apps titles:titles]];
  }
  [counts addEntriesFromDictionary:@{@"All Runs" : @(total), @"Unused" : @(unused), @"Ended" : @(ended)}];
  if ([_counts isEqual:counts] && [_names isEqual:titles] && [_rows isEqual:rows]) {
    return;
  }
  _counts = counts;
  _names = titles;
  _apps = apps;
  _rows = rows;
  if (![rows containsObject:_selection]) {
    _selection = @"All Runs";
  }
  _updating = YES;
  [_list reloadData];
  [_list selectRowIndexes:[NSIndexSet indexSetWithIndex:[_rows indexOfObject:_selection]] byExtendingSelection:NO];
  _updating = NO;
}
// The ones used last, by name, and the one that is shown.
- (NSArray<NSString *> *)rowsOf:(NSArray<SRApp *> *)apps titles:(NSMutableDictionary<NSString *, NSString *> *)titles {
  NSCountedSet *called = [NSCountedSet setWithArray:[apps valueForKey:@"name"]];
  NSMutableArray<NSString *> *shown = [NSMutableArray array];
  for (SRApp *a in apps) {
    NSString *key = SRAppPageKey(a);
    titles[key] = [called countForObject:a.name] > 1 ? [NSString stringWithFormat:@"%@ (%@)", a.name, a.identifier] : a.name;
    if (_allApps || shown.count < kMostApps || [key isEqual:_selection]) {
      [shown addObject:key];
    }
  }
  [shown sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
    return [titles[a] localizedStandardCompare:titles[b]];
  }];
  if (shown.count < apps.count) {
    titles[kMore] = [NSString stringWithFormat:@"Show %lu More", (unsigned long)(apps.count - shown.count)];
    [shown addObject:kMore];
  }
  return shown;
}
- (SRApp *)appOf:(NSString *)row {
  for (SRApp *a in _apps) {
    if ([row isEqual:SRAppPageKey(a)]) {
      return a;
    }
  }
  return nil;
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
  return [item isEqual:@"Checkouts"] || [item isEqual:@"Apps"];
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
  if ([item isEqual:kMore]) {
    label.textColor = NSColor.secondaryLabelColor;
    return label;
  }
  SRApp *app = [self appOf:item];
  NSString *symbol = @{@"All Runs" : @"square.grid.2x2", @"Unused" : @"moon.zzz", @"Ended" : @"clock.arrow.circlepath"}[item] ?: app ? @"app.dashed" : @"arrow.triangle.branch";
  NSImageView *icon = [NSImageView imageViewWithImage:app.builds.firstObject.app.icon ?: [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil]];
  [icon.widthAnchor constraintEqualToConstant:18].active = [icon.heightAnchor constraintEqualToConstant:18].active = YES;
  NSTextField *count = [NSTextField labelWithString:[_counts[item] stringValue] ?: @""];
  count.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
  count.textColor = NSColor.secondaryLabelColor;
  [label setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  [label setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView *row = [NSStackView stackViewWithViews:@[ icon, label, count ]];
  row.toolTip = app.identifier ?: item;
  return row;
}
- (void)outlineViewSelectionDidChange:(NSNotification *)note {
  if (!_updating && _list.selectedRow >= 0) {
    NSString *row = [_list itemAtRow:_list.selectedRow];
    if ([row isEqual:kMore]) {
      _allApps = YES;
      self.onSelect();
      return;
    }
    _selection = row;
    [NSUserDefaults.standardUserDefaults setObject:_selection forKey:@"RunSidebar"];
    self.onSelect();
  }
}
@end
