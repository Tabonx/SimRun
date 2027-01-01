// ax.m — the app's accessibility elements as scripts see them (native.ax, used by js/snapshot.js and js/locator.js).
//
// They are asked for in the app, by the method through which AppKit answers other apps.
//
// Each element becomes a record like that of an iOS app (src/sim/shims/app/script/ax.m), with more fields: `depth`, how far it is
// indented below the elements before it, `row`, the ref of the row that it is or is in, `help`, and `shortcut`, of a menu item. Its groups begin
// with the window that it is in.
#import "mac.h"
#include "script/script.h"

@interface NSObject (SRAccessibility)
- (id)_accessibilityValueForAttribute:(NSString *)attribute clientError:(NSInteger *)error;
- (NSArray<NSString *> *)_accessibilityAttributeNamesClientError:(NSInteger *)error;
@end

static id Get(id e, NSString *attribute) {
  NSInteger error = 0;
  @try {
    return [e _accessibilityValueForAttribute:attribute clientError:&error];
  } @catch (NSException *exception) {   // of the app's own view
    return nil;
  }
}
static NSString *Text(id e, NSString *attribute) {
  id v = Get(e, attribute);
  v = [v isKindOfClass:NSAttributedString.class] ? [v string] : v;
  return [v isKindOfClass:NSNumber.class] ? [v stringValue] : [v isKindOfClass:NSString.class] ? v : @"";
}
static NSArray *List(id e, NSString *attribute) {
  id v = Get(e, attribute);
  return [v isKindOfClass:NSArray.class] ? v : @[];
}
static NSString *IdentifierOf(id e) {
  NSString *identifier = Text(e, NSAccessibilityIdentifierAttribute);
  return [identifier hasPrefix:@"_NS:"] ? @"" : identifier;   // of a view in a nib without one
}
static NSString *First(NSArray<NSString *> *texts) {
  for (NSString *text in texts) {
    if (text.length) {
      return text;
    }
  }
  return @"";
}

// SwiftUI makes its elements, and names the controls of AppKit that it uses, once somebody has asked AppKit for an element, as any
// accessibility client does. What a window showed before that stays without a name.
void SRMacWake(void) {
  AXUIElementRef app = AXUIElementCreateApplication(getpid());
  CFTypeRef role = NULL;
  if (AXUIElementCopyAttributeValue(app, kAXRoleAttribute, &role) == kAXErrorSuccess) {
    CFRelease(role);
  }
  CFRelease(app);
}

// ---------------------------------------------------------------- one element
static CGPoint gOrigin;   // of all windows, on the screen
static id gFocused;

NSDictionary *SRMacBox(CGRect r) {
  return @{ @"x": @(r.origin.x), @"y": @(r.origin.y), @"width": @(r.size.width), @"height": @(r.size.height) };
}
static CGRect FromScreen(NSRect r) {   // from the lower left corner of the first screen
  return CGRectMake(r.origin.x - gOrigin.x, NSMaxY(NSScreen.screens.firstObject.frame) - NSMaxY(r) - gOrigin.y, r.size.width, r.size.height);
}
CGRect SRMacFrame(id e) {
  NSValue *at = Get(e, NSAccessibilityPositionAttribute), *size = Get(e, NSAccessibilitySizeAttribute);
  if (![at isKindOfClass:NSValue.class] || ![size isKindOfClass:NSValue.class]) {
    return CGRectNull;
  }
  return FromScreen((NSRect){ at.pointValue, size.sizeValue });
}

// AppKit makes some elements anew each time it is asked, a row of a table for one, and lets go of them at once. They are kept until the next
// look at their window, in which one that looks the same goes on with the ref.
// In a list it has to be in the same row too, and one whose row isn't known is like no other.
static NSMapTable<NSWindow *, NSArray<NSArray *> *> *gMade;   // [looks, element], and for a row [what tells it from others, element]
static NSMutableArray<NSArray *> *gFound;                     // in the window that is looked at: [looks, element, record]
static NSMutableArray<NSArray *> *gContainers;                // the same of what they are in
static id gRow;                                               // the record of the row that is looked at, a list whose row isn't known, or nil
static void Found(NSMutableDictionary *record, id e, id item, NSMutableArray *found) {
  BOOL lasts = [e isKindOfClass:NSView.class] || [e isKindOfClass:NSCell.class] || [e isKindOfClass:NSWindow.class] ||
               [NSBundle bundleForClass:[e class]] != [NSBundle bundleForClass:NSView.class];
  BOOL usedAgain = [gRow isKindOfClass:NSTableView.class] || [gRow isKindOfClass:NSCollectionView.class];
  record[@"row"] = !gRow || [gRow isKindOfClass:NSDictionary.class] ? gRow : lasts && !usedAgain ? record : @{ @"ref": NSUUID.UUID.UUIDString };
  id looks = item ?: lasts ? @"" : [@[ record[@"role"] ?: record[@"kind"], record[@"name"], record[@"id"] ?: @"" ] componentsJoinedByString:@"\n"];
  [found addObject:@[ looks, e, record ]];
}
static void GiveRefs(NSWindow *window) {
  [gFound addObjectsFromArray:gContainers];   // last, as a snapshot shows no refs of them
  NSHashTable *now = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
  for (NSArray *found in gFound) {
    [now addObject:found[1]];
  }
  NSMutableDictionary<id, NSMutableArray *> *gone = [NSMutableDictionary dictionary];
  for (NSArray *made in [gMade objectForKey:window]) {
    if (![now containsObject:made[1]]) {
      gone[made[0]] = gone[made[0]] ?: [NSMutableArray array];
      [gone[made[0]] addObject:made[1]];
    }
  }
  NSMutableArray *made = [NSMutableArray array];
  for (NSArray *found in gFound) {
    NSMutableArray *before = gone[found[0]];
    if (before.count && SRMoveRef(before[0], found[1])) {
      [before removeObjectAtIndex:0];
    }
    found[2][@"ref"] = SRRefFor(found[1]);
    if (![found[0] isEqual:@""]) {
      [made addObject:@[ found[0], found[1] ]];
    }
  }
  for (NSArray *found in gFound) {
    NSMutableDictionary *record = found[2], *row = record[@"row"];
    if (row != record) {
      record[@"ref"] = SRRefInRow(found[1], row[@"ref"]);
    }
    record[@"row"] = row[@"ref"];
  }
  [gMade setObject:made forKey:window];
}

// What a snapshot shows as the header of the elements in it.
static NSMutableDictionary *Group(id e, NSString *kind, NSString *name, CGRect clip) {
  CGRect frame = SRMacFrame(e), seen = CGRectIntersection(frame, clip);
  NSMutableDictionary *group = [@{ @"kind": kind, @"name": name, @"help": Text(e, NSAccessibilityHelpAttribute), @"frame": SRMacBox(CGRectIsNull(frame) ? CGRectZero : frame),
                                   @"visibleFrame": SRMacBox(CGRectIsNull(seen) ? CGRectZero : seen) } mutableCopy];
  Found(group, e, nil, gContainers);
  return group;
}

static NSString *RoleOf(NSString *role, NSString *subrole) {
  static NSDictionary *byRole, *bySubrole;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    bySubrole = @{ @"AXSwitch": @"switch", @"AXToggle": @"switch", @"AXTabButton": @"tab", @"AXSortButton": @"columnheader" };
    byRole = @{ @"AXButton": @"button", @"AXMenuButton": @"button", @"AXPopUpButton": @"combobox", @"AXComboBox": @"combobox", @"AXCheckBox": @"checkbox",
                @"AXRadioButton": @"radio", @"AXTextField": @"textbox", @"AXTextArea": @"textbox", @"AXStaticText": @"text", @"AXHeading": @"heading",
                @"AXLink": @"link", @"AXImage": @"image", @"AXSlider": @"slider", @"AXIncrementor": @"spinbutton", @"AXProgressIndicator": @"progressbar",
                @"AXBusyIndicator": @"progressbar", @"AXLevelIndicator": @"progressbar", @"AXDisclosureTriangle": @"disclosure", @"AXRow": @"row",
                @"AXMenuItem": @"menuitem", @"AXDateTimeArea": @"textbox", @"AXColorWell": @"button" };
  });
  if ([subrole isEqual:@"AXSearchField"] && ![role isEqual:@"AXButton"]) {   // a button while it is collapsed in a toolbar
    return @"searchbox";
  }
  return bySubrole[subrole] ?: byRole[role] ?: @"element";
}

// The name of what e is titled by.
static NSString *TitleOf(id e) {
  id title = Get(e, NSAccessibilityTitleUIElementAttribute);
  return title ? First(@[ Text(title, NSAccessibilityDescriptionAttribute), Text(title, NSAccessibilityValueAttribute), Text(title, NSAccessibilityTitleAttribute) ]) : @"";
}

// What a date picker shows, in the same format for each user.
static NSDateFormatter *FormatOf(NSDatePickerCell *picker) {
  NSDatePickerElementFlags shown = picker.datePickerElements;
  NSMutableArray *parts = [NSMutableArray array];
  if (shown & NSDatePickerElementFlagYearMonth) {
    [parts addObject:(shown & NSDatePickerElementFlagYearMonthDay) == NSDatePickerElementFlagYearMonthDay ? @"yyyy-MM-dd" : @"yyyy-MM"];
  }
  if (shown & NSDatePickerElementFlagHourMinute) {
    [parts addObject:(shown & NSDatePickerElementFlagHourMinuteSecond) == NSDatePickerElementFlagHourMinuteSecond ? @"HH:mm:ss" : @"HH:mm"];
  }
  NSDateFormatter *format = [NSDateFormatter new];
  format.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
  format.timeZone = picker.timeZone ?: NSTimeZone.defaultTimeZone;
  format.dateFormat = [parts componentsJoinedByString:@" "];
  return format;
}
static NSString *DateOf(NSDatePickerCell *picker) {
  return [FormatOf(picker) stringFromDate:picker.dateValue];
}
// What the picker doesn't show stays as it is. What is wrong with text, or nil.
static NSString *PickDate(NSDatePickerCell *picker, NSString *text) {
  NSDateFormatter *format = FormatOf(picker);
  NSDate *given = [format dateFromString:text];
  if (!given) {
    return [@"takes a date as " stringByAppendingString:format.dateFormat];
  }
  NSDate *before = picker.dateValue;
  NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
  calendar.timeZone = format.timeZone;
  NSDatePickerElementFlags shown = picker.datePickerElements;
  NSDateComponents *day = [calendar components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay fromDate:shown & NSDatePickerElementFlagYearMonth ? given : picker.dateValue];
  NSDateComponents *time = [calendar components:NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond fromDate:shown & NSDatePickerElementFlagHourMinute ? given : picker.dateValue];
  day.hour = time.hour;
  day.minute = time.minute;
  day.second = time.second;
  picker.dateValue = [calendar dateFromComponents:day];
  NSString *taken = DateOf(picker);
  if (![taken isEqual:[format stringFromDate:given]]) {
    picker.dateValue = before;
    return [@"takes no such date. The nearest it takes: " stringByAppendingString:taken];
  }
  NSControl *view = (NSControl *)picker.controlView;
  [view sendAction:view.action to:view.target];
  return nil;
}

// A label is no element of its own but part of the name of each that it is the title of. One with an identifier is, and a text with one goes
// without the label.
static id LabelOf(id e) {
  id title = NSAccessibilityUnignoredDescendant(Get(e, NSAccessibilityTitleUIElementAttribute));   // the cell of a view
  BOOL named = [RoleOf(Text(e, NSAccessibilityRoleAttribute), @"") isEqual:@"text"] && IdentifierOf(e).length;
  return !named && [Text(title, NSAccessibilityRoleAttribute) isEqual:NSAccessibilityStaticTextRole] && !IdentifierOf(title).length ? title : nil;
}
static BOOL IsLabel(id text) {
  for (id e in List(text, NSAccessibilityServesAsTitleForUIElementsAttribute)) {
    if ([LabelOf(NSAccessibilityUnignoredDescendant(e)) isEqual:text]) {
      return YES;
    }
  }
  return NO;
}

static const void *kMerged = &kMerged;   // of a row: what has no line of its own in it, containers and the texts that it is named after

// Those that the app names. SwiftUI's elements have none in accessibilityCustomActions.
static NSArray<NSAccessibilityCustomAction *> *OwnActions(id e) {
  if ([e isKindOfClass:NSClassFromString(@"NSToolbarItemViewer")]) {   // AppKit's own "Move next" and "Remove from toolbar"
    return @[];
  }
  Class pressing = NSClassFromString(@"SwiftUI.AppKitAccessibilitySystemAction");   // "press" of a switch, "increment" of a stepper
  return [List(e, @"AXCustomActions") filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id action, NSDictionary *bindings) {
    return ![action isKindOfClass:pressing];
  }]];
}
static NSArray *Without(NSArray *actions, NSArray *others) {
  return [actions filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT name IN %@", [others valueForKey:@"name"]]];
}
static NSArray<NSAccessibilityCustomAction *> *ActionsOf(id e) {
  NSArray *own = OwnActions(e), *all = own;
  for (id merged in objc_getAssociatedObject(e, kMerged)) {
    NSArray *more = Without(OwnActions(merged), own);   // all in a row repeats the row's
    for (id inside in more.count ? List(merged, NSAccessibilityChildrenAttribute) : @[]) {   // and a cell those of its view
      more = Without(more, OwnActions(inside));
    }
    // SwiftUI gives an action of a stack to each text in it
    BOOL repeats = [merged isKindOfClass:NSClassFromString(@"SwiftUI.AccessibilityNode")] && [Text(merged, NSAccessibilityRoleAttribute) isEqual:NSAccessibilityStaticTextRole];
    all = [all arrayByAddingObjectsFromArray:repeats ? Without(more, all) : more];
  }
  return all;
}

static BOOL IsOn(id e) {
  return [Text(e, NSAccessibilityValueAttribute) isEqual:@"1"];
}

static NSMutableDictionary *Record(id e, NSArray *groups, CGRect clip, NSUInteger depth) {
  NSString *axRole = Text(e, NSAccessibilityRoleAttribute), *subrole = Text(e, NSAccessibilitySubroleAttribute), *role = RoleOf(axRole, subrole);
  NSString *value = Text(e, NSAccessibilityValueAttribute), *identifier = IdentifierOf(e);
  NSString *title = Text(e, NSAccessibilityTitleAttribute), *name = First(@[ Text(e, NSAccessibilityDescriptionAttribute), title ]);
  if (title.length && [e isKindOfClass:NSButtonCell.class] && [name isEqual:[e image].accessibilityDescription]) {
    name = title;
  }
  BOOL selected = NO;
  if ([role isEqual:@"text"] || [role isEqual:@"heading"]) {   // a label with a badge has both
    name = First(@[ name, value ]);
    value = [name isEqual:value] ? @"" : value;
  } else {
    name = First(@[ name, TitleOf(e) ]);
  }
  if (LabelOf(e) && ![name isEqual:TitleOf(e)]) {
    name = [NSString stringWithFormat:@"%@, %@", TitleOf(e), name];
  }
  if ([role isEqual:@"checkbox"] || [role isEqual:@"switch"]) {
    value = @{ @"0": @"off", @"1": @"on", @"2": @"mixed" }[value] ?: value;
  } else if ([role isEqual:@"radio"] || [role isEqual:@"tab"]) {
    selected = IsOn(e);
    value = @"";
  } else if ([role isEqual:@"disclosure"]) {
    value = IsOn(e) ? @"expanded" : @"collapsed";
  } else if ([role isEqual:@"row"]) {
    selected = [Get(e, NSAccessibilitySelectedAttribute) isEqual:@YES];
    value = @"";
  } else if ([Get(e, NSAccessibilityValueAttribute) isKindOfClass:NSDate.class] && [e respondsToSelector:@selector(datePickerElements)]) {
    value = DateOf(e);
  } else if ([axRole isEqual:NSAccessibilityColorWellRole]) {   // AppKit's own name of the color
    value = @"";
  } else if ([@[ @"textbox", @"searchbox", @"combobox" ] containsObject:role]) {   // an empty one's value is its placeholder, as on iOS
    if ([subrole isEqual:NSAccessibilitySecureTextFieldSubrole]) {   // as on iOS
      value = [@"" stringByPaddingToLength:value.length withString:@"•" startingAtIndex:0];
    }
    NSString *placeholder = Text(e, NSAccessibilityPlaceholderValueAttribute);
    if (!name.length) {
      name = placeholder;
    } else if (!value.length) {
      value = placeholder;
    }
  } else {
    value = First(@[ Text(e, NSAccessibilityValueDescriptionAttribute), value ]);
  }
  NSString *help = Text(e, NSAccessibilityHelpAttribute);
  name = First(@[ name, help ]);
  if ([e isKindOfClass:NSClassFromString(@"NSToolbarItemViewer")]) {   // accessibility doesn't tell which tab of the settings is open
    NSToolbar *bar = [(NSView *)e window].toolbar;
    NSString *item = [[e valueForKey:@"item"] itemIdentifier];
    if ([bar.delegate respondsToSelector:@selector(toolbarSelectableItemIdentifiers:)] && [[bar.delegate toolbarSelectableItemIdentifiers:bar] containsObject:item]) {
      role = @"tab";
      selected = [bar.selectedItemIdentifier isEqual:item];
    }
  }
  BOOL disabled = [Get(e, NSAccessibilityEnabledAttribute) isEqual:@NO];
  if (disabled) {   // NO is also what one says that can't be disabled
    NSInteger error = 0;
    disabled = [[e _accessibilityAttributeNamesClientError:&error] containsObject:NSAccessibilityEnabledAttribute];
  }
  CGRect frame = SRMacFrame(e), seen = CGRectIntersection(frame, clip);
  BOOL visible = !CGRectIsNull(seen) && seen.size.width >= 1 && seen.size.height >= 1;
  return [@{ @"role": role, @"name": name, @"value": value, @"id": identifier, @"help": help,
             @"traits": subrole.length ? @[ axRole, subrole ] : @[ axRole ], @"selected": @(selected), @"disabled": @(disabled), @"focused": @((BOOL)(e == gFocused)),
             @"frame": SRMacBox(CGRectIsNull(frame) ? CGRectZero : frame), @"visible": @(visible), @"visibleFrame": SRMacBox(visible ? seen : CGRectZero),
             @"tapPoint": visible ? @{ @"x": @(CGRectGetMidX(seen)), @"y": @(CGRectGetMidY(seen)) } : NSNull.null, @"groups": groups, @"depth": @(depth) } mutableCopy];
}

// ---------------------------------------------------------------- walking
static void Collect(id e, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out);

static void CollectAll(NSArray *elements, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out) {
  for (id e in elements) {
    Collect(e, groups, clip, depth, out);
  }
}

static NSMutableArray *gPassed;   // the containers in the row that is looked at
// A row is one element, named after its texts. What else is in it, and a text with an identifier of its own, is below it.
static void CollectRow(id row, id item, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out) {
  NSMutableArray *inside = [NSMutableArray array], *texts = [NSMutableArray array], *names = [NSMutableArray array], *outerPassed = gPassed, *merged;
  NSMutableDictionary *record = Record(row, groups, clip, depth);
  id outer = gRow;
  gRow = item ? record : gRow ?: row;
  gPassed = merged = [NSMutableArray array];
  Found(record, row, item, gFound);
  CollectAll(List(row, NSAccessibilityChildrenAttribute), groups, clip, depth + 1, inside);
  gRow = outer;
  gPassed = outerPassed;
  for (NSDictionary *r in inside) {
    if ([r[@"role"] isEqual:@"text"] || [r[@"role"] isEqual:@"heading"]) {
      [texts addObject:r];
    }
  }
  if (inside.count == 1 && [texts.firstObject[@"role"] isEqual:@"heading"]) {   // of a section
    [inside[0] setObject:@(depth) forKey:@"depth"];
    [out addObject:inside[0]];
    return;
  }
  NSSet *identifiers = [NSSet setWithArray:[texts valueForKey:@"id"]];
  if (identifiers.count == 1 && ![record[@"id"] length]) {
    record[@"id"] = identifiers.anyObject;
  }
  for (NSDictionary *r in texts) {
    if (identifiers.count == 1 || ![r[@"id"] length]) {
      [names addObject:r[@"name"]];
      if ([r[@"value"] length]) {
        [names addObject:r[@"value"]];
      }
      record[@"help"] = First(@[ record[@"help"], [r[@"help"] isEqual:r[@"name"]] ? @"" : r[@"help"] ]);
      [inside removeObjectIdenticalTo:r];
      [merged addObject:[gFound objectAtIndex:[gFound indexOfObjectPassingTest:^BOOL(NSArray *found, NSUInteger i, BOOL *stop) {
        return found[2] == r;
      }]][1]];
    }
  }
  objc_setAssociatedObject(row, kMerged, merged, OBJC_ASSOCIATION_RETAIN);
  record[@"name"] = First(@[ [names componentsJoinedByString:@", "], record[@"name"] ]);
  for (NSMutableDictionary *r in inside) {
    r[@"groups"] = groups;
    if ([r[@"role"] isEqual:@"disclosure"]) {
      r[@"name"] = First(@[ r[@"name"], record[@"name"] ]);
      r[@"id"] = @"";   // the same in each row
    }
  }
  [out addObject:record];
  [out addObjectsFromArray:inside];
}

// What tells a row from the others: its item, or in a table, which has none, its number and the view that shows it, as views are used again.
// An old table has no views either, but cells that draw the texts.
static id ItemOf(NSTableView *table, NSInteger row) {
  if ([table isKindOfClass:NSOutlineView.class]) {
    return [(NSOutlineView *)table itemAtRow:row];
  }
  if (![table isKindOfClass:NSTableView.class]) {
    return nil;
  }
  NSView *view = [table rowViewAtRow:row makeIfNecessary:NO];
  NSMutableArray *item = [NSMutableArray arrayWithObject:@(row)];
  for (NSInteger column = 0; !view && column < table.numberOfColumns; column++) {
    NSCell *cell = [table preparedCellAtColumn:column row:row];
    if (!cell) {
      return nil;
    }
    [item addObject:cell.stringValue];
  }
  return view ? @[ @(row), view ] : item;
}

static void CollectTable(id table, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out) {
  NSArray *rows = List(table, NSAccessibilityVisibleRowsAttribute);
  NSUInteger count = List(table, NSAccessibilityRowsAttribute).count;
  NSString *kind = List(table, NSAccessibilityColumnsAttribute).count > 1 ? @"table" : @"list";
  NSMutableDictionary *group = Group(table, kind, First(@[ Text(table, NSAccessibilityDescriptionAttribute), TitleOf(table) ]), clip);
  if (rows.count < count) {
    group[@"note"] = [NSString stringWithFormat:@"%lu of %lu rows", rows.count, count];
  }
  groups = [groups arrayByAddingObject:group];
  id header = Get(table, NSAccessibilityHeaderAttribute), outer = gRow;
  if (header) {
    gRow = group;
    Collect(header, groups, clip, depth, out);
  }
  gRow = table;
  for (id row in rows) {
    BOOL outline = [Text(row, NSAccessibilitySubroleAttribute) isEqual:NSAccessibilityOutlineRowSubrole];
    id item = ItemOf(table, [Get(row, NSAccessibilityIndexAttribute) integerValue]);
    CollectRow(row, item ? @[ table, item ] : nil, groups, clip, depth + (outline ? [Get(row, NSAccessibilityDisclosureLevelAttribute) unsignedIntegerValue] : 0), out);
  }
  gRow = outer;
}

// The item of the collection view that e is in, or the list itself if it is in none, such as in a header.
static id ItemAround(id e, NSCollectionView *list) {
  while (e && ![e isKindOfClass:NSView.class]) {
    e = [e isKindOfClass:NSCell.class] ? [e controlView] : [e isKindOfClass:NSCollectionViewItem.class] ? [e view] : [e accessibilityParent];
  }
  for (NSCollectionViewItem *item in list.visibleItems) {
    if ([e isDescendantOf:item.view]) {
      return @{ @"ref": SRRowOf(item.view) };
    }
  }
  return list;
}

static NSHashTable *gWebViews;   // that were come across
static void CollectPage(NSView *web, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out) {
  [gWebViews addObject:web];
  SRPage *page = SRPageOf(web);
  NSString *title = [web valueForKey:@"title"] ?: @"";
  if (!page.elements.count) {
    NSMutableDictionary *record = Record(web, groups, clip, depth);
    [record addEntriesFromDictionary:@{ @"name": title, @"value": page.problem ?: @"there is nothing to read on the page" }];
    Found(record, web, nil, gFound);
    [out addObject:record];
    return;
  }
  NSMutableDictionary *group = Group(web, @"webView", title, clip);
  group[@"note"] = page.problem ?: @"";
  clip = CGRectIntersection(clip, SRMacFrame(web));
  for (SRWebElement *e in page.elements) {
    gRow = @{ @"ref": SRMacWebNode(e) };
    NSMutableDictionary *record = Record(e, [groups arrayByAddingObject:group], CGRectIntersection(clip, FromScreen(SRMacWebSeen(e))), depth);
    [record addEntriesFromDictionary:SRMacWebSays(e)];
    Found(record, e, nil, gFound);
    [out addObject:record];
  }
}

static void CollectIn(id e, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out);
static void Collect(id e, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out) {
  id outer = gRow;
  gRow = [gRow isKindOfClass:NSCollectionView.class] ? ItemAround(e, gRow) : gRow;
  CollectIn(e, groups, clip, depth, out);
  gRow = outer;
}

static void CollectIn(id e, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out) {
  static NSSet *leftOut, *leaves;
  static dispatch_once_t once;
  dispatch_once(&once, ^{   // windows are looked at one by one
    leftOut = [NSSet setWithArray:@[ @"AXScrollBar", @"AXSplitter", @"AXColumn", @"AXValueIndicator", @"AXGrowArea", @"AXWindow", @"AXSheet", @"AXPopover", @"AXDrawer", @"AXMenu",
                                     @"AXCloseButton", @"AXZoomButton", @"AXMinimizeButton", @"AXFullScreenButton" ]];
    leaves = [NSSet setWithArray:@[ @"AXIncrementor", @"AXSlider", @"AXPopUpButton", @"AXMenuButton", @"AXComboBox", @"AXTextField", @"AXTextArea", @"AXStaticText",
                                    @"AXDateTimeArea" ]];
  });
  NSString *role = Text(e, NSAccessibilityRoleAttribute);
  if ([leftOut containsObject:role] || [leftOut containsObject:Text(e, NSAccessibilitySubroleAttribute)] || [Get(e, NSAccessibilityHiddenAttribute) isEqual:@YES]) {
    return;
  }
  if ([role isEqual:NSAccessibilityRowRole]) {
    CollectRow(e, nil, groups, clip, depth, out);
    return;
  }
  if ([role isEqual:NSAccessibilityOutlineRole] || [role isEqual:NSAccessibilityTableRole]) {
    CollectTable(e, groups, clip, depth, out);
    return;
  }
  Class webView = NSClassFromString(@"WKWebView");
  if (webView && [e isKindOfClass:webView]) {
    CollectPage(e, groups, clip, depth, out);
    return;
  }
  NSArray *children = List(e, NSAccessibilityChildrenAttribute);
  BOOL split = [role isEqual:NSAccessibilityPopUpButtonRole] && [Text(children.firstObject, NSAccessibilityRoleAttribute) isEqual:NSAccessibilityButtonRole];
  BOOL known = !split && ![RoleOf(role, @"") isEqual:@"element"];   // a menu with an action of its own is two buttons
  children = !split && [leaves containsObject:role] ? @[] : children;
  if (known || !children.count) {
    NSMutableDictionary *record = Record(e, groups, clip, depth);
    BOOL says = [record[@"name"] length] || [record[@"value"] length] || [record[@"id"] length];
    BOOL shown = says || (known && ![@[ @"text", @"heading", @"image" ] containsObject:record[@"role"]]);
    if (shown && !IsLabel(e)) {
      Found(record, e, nil, gFound);
      [out addObject:record];
    }
    CollectAll(children, groups, clip, depth + 1, out);
    return;
  }
  if ([role isEqual:NSAccessibilityScrollAreaRole]) {
    clip = CGRectIntersection(clip, SRMacFrame(e));
  }
  NSString *name = First(@[ Text(e, NSAccessibilityDescriptionAttribute), Text(e, NSAccessibilityTitleAttribute), TitleOf(e) ]);
  NSString *kind = [role isEqual:NSAccessibilityToolbarRole] ? @"toolbar" : [role isEqual:NSAccessibilityListRole] ? @"list" : name.length || (!gPassed && OwnActions(e).count) ? @"group" : nil;
  groups = kind ? [groups arrayByAddingObject:Group(e, kind, name, clip)] : groups;
  if ([kind isEqual:@"list"] && (!gRow || [e isKindOfClass:NSCollectionView.class])) {
    gRow = e;
  }
  [gPassed addObject:e];
  CollectAll(children, groups, clip, depth, out);
}

// ---------------------------------------------------------------- windows
static NSString *KindOf(NSWindow *window) {
  NSString *role = Text(window, NSAccessibilityRoleAttribute);
  if ([@[ NSAccessibilityPopoverRole, NSAccessibilityHelpTagRole ] containsObject:role]) {
    return [role isEqual:NSAccessibilityPopoverRole] ? @"popover" : @"tooltip";
  }
  BOOL asks = [Text(window, NSAccessibilitySubroleAttribute) isEqual:NSAccessibilityDialogSubrole] || [window isKindOfClass:NSClassFromString(@"_NSAlertPanel")];
  return asks ? @"dialog" : window.sheetParent ? @"sheet" : @"window";
}

static NSArray *GroupsOf(NSWindow *window, BOOL alone) {
  NSString *kind = KindOf(window);
  NSMutableDictionary *group = Group(window, kind, window.title ?: @"", CGRectInfinite);
  CGRect f = SRMacFrame(window);
  NSMutableArray *note = [NSMutableArray array];
  if (window == NSApp.keyWindow) {   // a popover says it is too
    [note addObject:@"key"];
  }
  if (!alone && [kind isEqual:@"window"]) {
    [note addObject:[NSString stringWithFormat:@"%gx%g at %g,%g", f.size.width, f.size.height, f.origin.x, f.origin.y]];
  }
  group[@"window"] = @(window.windowNumber);
  group[@"note"] = [note componentsJoinedByString:@", "];
  NSWindow *parent = window.sheetParent ?: [kind isEqual:@"popover"] && !SRMacIsStatusItem(window.parentWindow) ? window.parentWindow : nil;
  return [parent ? GroupsOf(parent, alone) : @[] arrayByAddingObject:group];
}

// Whether a sheet, or a modal window, keeps the user from it.
static BOOL IsBlocked(NSWindow *window) {
  if (window.attachedSheet) {
    return YES;
  }
  NSWindow *modal = NSApp.modalWindow;
  for (NSWindow *w = window; modal && w != modal; w = w.sheetParent ?: w.parentWindow) {
    if (!w) {
      return YES;
    }
  }
  return NO;
}

static NSArray *ToolbarFirst(NSArray *children) {
  return [children sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(id a, id b) {
    return [@([b isKindOfClass:NSClassFromString(@"NSToolbarView")]) compare:@([a isKindOfClass:NSClassFromString(@"NSToolbarView")])];
  }];
}

static NSString *NameOf(NSWindow *window) {
  for (id view in window.contentView.subviews) {   // accessibility has no name of a tooltip
    if ([KindOf(window) isEqual:@"tooltip"] && [view respondsToSelector:@selector(attributedString)]) {
      return [view attributedString].string;
    }
  }
  return window.title;
}

// One in which there is nothing else
static NSDictionary *WindowItself(NSWindow *window, NSArray *groups) {
  NSMutableDictionary *record = Record(window, [groups subarrayWithRange:NSMakeRange(0, groups.count - 1)], CGRectInfinite, 0);
  [record addEntriesFromDictionary:@{ @"role": KindOf(window), @"name": NameOf(window), @"value": @"", @"id": @"" }];
  Found(record, window, nil, gFound);
  return record;
}

static NSArray *CollectWindows(BOOL behind) {
  NSArray<NSWindow *> *windows = SRMacWindows();
  gOrigin = SRMacBounds().origin;
  gFocused = Get(NSApp, NSAccessibilityFocusedUIElementAttribute);
  gWebViews = [NSHashTable weakObjectsHashTable];
  NSMutableArray *out = [NSMutableArray array];
  NSArray<NSDictionary *> *menu = SRMacOpenMenuItems();
  if (menu) {
    [out addObjectsFromArray:menu];
    if (!behind) {
      return out;
    }
  }
  gMade = gMade ?: [NSMapTable weakToStrongObjectsMapTable];
  for (NSWindow *window in gMade.keyEnumerator.allObjects) {
    if (!window.visible) {   // what was in it may hold it
      [gMade removeObjectForKey:window];
    }
  }
  NSUInteger count = 0;
  for (NSWindow *window in windows) {
    count += [KindOf(window) isEqual:@"window"];
  }
  for (NSWindow *window in windows) {
    if ((!behind && IsBlocked(window)) || [window isKindOfClass:NSClassFromString(@"NSPopupMenuWindow")]) {
      continue;
    }
    gFound = [NSMutableArray array];
    gContainers = [NSMutableArray array];
    NSMutableArray *inside = [NSMutableArray array];
    NSArray *groups = GroupsOf(window, count == 1), *children = List(window, NSAccessibilityChildrenAttribute);
    for (id e in ToolbarFirst(children)) {
      BOOL title = [Text(e, NSAccessibilityRoleAttribute) isEqual:NSAccessibilityStaticTextRole] && [Text(e, NSAccessibilityValueAttribute) isEqual:window.title];
      if (!title) {
        Collect(e, groups, SRMacFrame(window), 0, inside);
      }
    }
    if (!inside.count) {
      [inside addObject:WindowItself(window, groups)];
    }
    GiveRefs(window);
    [out addObjectsFromArray:inside];
  }
  NSArray<NSWindow *> *items = SRMacStatusItems();
  if (!items.count) {
    return out;
  }
  CGRect around = CGRectNull;
  for (NSWindow *window in items) {
    around = CGRectUnion(around, SRMacFrame(window));
  }
  NSDictionary *bar = @{ @"ref": SRRefFor(NSStatusBar.systemStatusBar), @"kind": @"menubar", @"name": @"", @"frame": SRMacBox(around), @"visibleFrame": SRMacBox(around) };
  for (NSWindow *window in items) {
    gFound = [NSMutableArray array];
    gContainers = [NSMutableArray array];
    Collect(NSAccessibilityUnignoredDescendant(window.contentView), @[ bar ], SRMacFrame(window), 0, out);
    GiveRefs(window);
  }
  return out;
}

// ---------------------------------------------------------------- acting on them
static NSView *ViewOf(id e) {
  for (; e; e = Get(e, NSAccessibilityParentAttribute)) {
    NSView *view = [e isKindOfClass:NSCell.class] ? [e controlView] : e;
    if ([view isKindOfClass:NSView.class]) {
      return view;
    }
  }
  return nil;
}
static NSWindow *WindowOf(id e) {
  return [e isKindOfClass:NSWindow.class] ? e : ViewOf(e).window ?: Get(e, NSAccessibilityWindowAttribute);
}
static BOOL IsIn(id e, id container) {
  for (int i = 0; e && i < 100; i++) {
    if ([e isEqual:container]) {
      return YES;
    }
    e = Get(e, NSAccessibilityParentAttribute);
  }
  return NO;
}

static BOOL IsHosting(NSView *view) {   // what SwiftUI draws into
  for (Class class = view.class; class; class = class_getSuperclass(class)) {
    if (strstr(class_getName(class), "HostingView")) {
      return YES;
    }
  }
  return NO;
}

// What takes a click at p instead of e; nil: nothing does.
static NSString *CoverAt(CGPoint p, id e) {
  NSWindow *window = WindowOf(e), *front = SRMacWindowAt(p);
  if (front != window) {
    return [NSString stringWithFormat:@"the window \"%@\"", front.title ?: @""];
  }
  NSView *hit = SRMacViewAt(window, p), *own = ViewOf(e);
  if (![hit isDescendantOf:own] && ![own isDescendantOf:hit]) {
    return [NSString stringWithFormat:@"a %@", hit.className];
  }
  if (hit != own && IsHosting(hit) && [own isDescendantOf:hit] && [own hitTest:[own.superview convertPoint:[window convertPointFromScreen:SRMacOnScreen(p)] fromView:nil]]) {
    return @"what is drawn over it";
  }
  if (own != e && [own isKindOfClass:NSClassFromString(@"WKWebView")]) {   // what lies over it on the page the page tells (webpage.js)
    return SRMacWebScrollsAt(own, SRMacOnScreen(p)) ? @"the page's scroller" : nil;
  }
  static NSSet *acting;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    acting = [NSSet setWithArray:@[ @"button", @"link", @"textbox", @"searchbox", @"checkbox", @"switch", @"radio", @"tab", @"combobox", @"slider", @"spinbutton", @"disclosure" ]];
  });
  id drawn = NSAccessibilityUnignoredAncestor([window accessibilityHitTest:SRMacOnScreen(p)]);
  if (!drawn || IsIn(drawn, e) || IsIn(e, drawn)) {
    return nil;
  }
  NSDictionary *record = Record(drawn, @[], CGRectInfinite, 0);
  return [acting containsObject:record[@"role"]] ? [NSString stringWithFormat:@"the %@ \"%@\"", record[@"role"], record[@"name"]] : nil;
}

static NSDictionary *TapPoint(id e, CGRect seen) {
  if ([e isKindOfClass:NSMenuItem.class] || [e isKindOfClass:NSWindow.class]) {   // nothing is clicked there
    return @{};
  }
  if (SRMacIsStatusItem(WindowOf(e))) {
    CGPoint p = CGPointMake(CGRectGetMidX(seen), CGRectGetMidY(seen));
    SRMacAimAt(WindowOf(e), p);
    return @{ @"x": @(p.x), @"y": @(p.y) };
  }
  NSMutableArray *points = [NSMutableArray array];
  NSString *covered = nil, *role = RoleOf(Text(e, NSAccessibilityRoleAttribute), @"");
  CGFloat box = MIN(8 / MAX(seen.size.width, 1), 0.5);   // of a radio button or a checkbox: between it and its title SwiftUI takes no click
  box = ![@[ @"radio", @"checkbox" ] containsObject:role] ? 0.5 : NSApp.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft ? 1 - box : box;
  BOOL onPage = [e isKindOfClass:NSClassFromString(@"SRWebElement")];
  NSArray *places = @[ @(CGPointMake(box, 0.5)), @(CGPointMake(0.5, 0.5)), @(CGPointMake(0.25, 0.5)), @(CGPointMake(0.75, 0.5)), @(CGPointMake(0.5, 0.25)), @(CGPointMake(0.5, 0.75)) ];
  CGFloat end = MIN(4 / MAX(seen.size.width, 1), 0.05);
  NSArray *ends = @[ @(CGPointMake(1 - end, 0.25)), @(CGPointMake(end, 0.75)), @(CGPointMake(end, 0.25)), @(CGPointMake(1 - end, 0.75)) ];   // of a link that goes on in the next line
  for (NSValue *at in onPage ? [places arrayByAddingObjectsFromArray:ends] : places) {
    CGPoint p = CGPointMake(seen.origin.x + at.pointValue.x * seen.size.width, seen.origin.y + at.pointValue.y * seen.size.height);
    NSString *cover = CoverAt(p, e);
    if (!cover) {
      [points addObject:@{ @"x": @(p.x), @"y": @(p.y) }];
    }
    if (!cover && !onPage) {
      break;
    }
    covered = covered ?: cover;
  }
  return points.count ? @{ @"x": points[0][@"x"], @"y": points[0][@"y"], @"points": points } : @{ @"covered": covered };
}

static BOOL ScrollIntoView(id e) {
  BOOL scrolled = SRMacWebScroll(e);
  NSValue *at = Get(e, NSAccessibilityPositionAttribute), *size = Get(e, NSAccessibilitySizeAttribute);
  NSRect frame = NSMakeRect(at.pointValue.x, at.pointValue.y, size.sizeValue.width, size.sizeValue.height);
  NSView *view = ViewOf(e);   // of what SwiftUI draws, the scroll view itself
  for (NSScrollView *scroll = view != e && [view isKindOfClass:NSScrollView.class] ? (id)view : view.enclosingScrollView; scroll; scroll = scroll.enclosingScrollView) {
    NSView *document = scroll.documentView;
    NSRect before = scroll.contentView.bounds;
    [document scrollRectToVisible:NSInsetRect([document convertRect:[scroll.window convertRectFromScreen:frame] fromView:nil], -8, -8)];
    scrolled = scrolled || !NSEqualRects(before, scroll.contentView.bounds);
  }
  return scrolled;
}

// Whether e has the action. Its methods are newer than its names, which AppKit's own cells still have.
static BOOL Do(id e, NSString *action, SEL method) {
  BOOL modern = [e respondsToSelector:method] && [e respondsToSelector:@selector(isAccessibilitySelectorAllowed:)] && [e isAccessibilitySelectorAllowed:method];
  BOOL named = [e respondsToSelector:@selector(accessibilityActionNames)] && [[e accessibilityActionNames] containsObject:action];
  if (!modern && !named) {
    return NO;
  }
  SRMacNothingCame(nil);
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{   // it may hold up the script
    if (named) {
      [e accessibilityPerformAction:action];
    } else {
      ((BOOL (*)(id, SEL))[e methodForSelector:method])(e, method);
    }
  });
  return YES;
}

// ---- sliders
static BOOL Range(id slider, double *least, double *most) {
  NSNumber *from = Get(slider, NSAccessibilityMinValueAttribute), *to = Get(slider, NSAccessibilityMaxValueAttribute);
  if (![from isKindOfClass:NSNumber.class] || ![to isKindOfClass:NSNumber.class] || to.doubleValue <= from.doubleValue || ![RoleOf(Text(slider, NSAccessibilityRoleAttribute), @"") isEqual:@"slider"]) {
    return NO;
  }
  *least = from.doubleValue;
  *most = to.doubleValue;
  return YES;
}

static void Dump(id e, int depth, BOOL all, NSMutableString *out) {
  NSString *role = Text(e, NSAccessibilityRoleAttribute);
  NSArray *children = List(e, NSAccessibilityChildrenAttribute);
  if (all || !children.count) {
    CGRect f = SRMacFrame(e);
    [out appendFormat:@"%*s%@ %@", depth * 2, "", NSStringFromClass([e class]), role];
    for (NSString *attribute in @[ NSAccessibilitySubroleAttribute, NSAccessibilityTitleAttribute, NSAccessibilityDescriptionAttribute, NSAccessibilityValueAttribute, NSAccessibilityIdentifierAttribute ]) {
      NSString *text = Text(e, attribute);
      if (text.length) {
        [out appendFormat:@" %@=\"%@\"", [attribute substringFromIndex:2], text];
      }
    }
    [out appendFormat:@" (%.0f,%.0f %.0fx%.0f)\n", f.origin.x, f.origin.y, f.size.width, f.size.height];
  }
  for (id k in children) {
    Dump(k, depth + all, all, out);
  }
}

// ---------------------------------------------------------------- fonts
static void AddFonts(id e, NSMutableArray<NSString *> *texts, NSMutableOrderedSet<NSString *> *fonts) {
  NSString *value = Text(e, NSAccessibilityValueAttribute);
  NSAttributedString *text = nil;
  @try {
    text = value.length && [e respondsToSelector:@selector(accessibilityAttributedStringForRange:)] ? [e accessibilityAttributedStringForRange:NSMakeRange(0, value.length)] : nil;
  } @catch (NSException *exception) {}   // of the app's own view
  [text enumerateAttribute:NSAccessibilityFontTextAttribute inRange:NSMakeRange(0, text.length) options:0 usingBlock:^(NSDictionary *font, NSRange range, BOOL *stop) {
    if (font) {
      [texts addObject:[text.string substringWithRange:range]];
      [fonts addObject:[NSString stringWithFormat:@"%@ %g", font[NSAccessibilityVisibleNameKey] ?: font[NSAccessibilityFontNameKey], [font[NSAccessibilityFontSizeKey] doubleValue]]];
    }
  }];
}
static void AddFontsIn(id e, NSMutableArray *texts, NSMutableOrderedSet *fonts) {
  for (id child in List(e, NSAccessibilityChildrenAttribute)) {
    AddFonts(child, texts, fonts);
    AddFontsIn(child, texts, fonts);
  }
}
static void AddFontsOfCell(NSCell *cell, NSMutableOrderedSet<NSString *> *fonts) {
  NSAttributedString *title = [cell isKindOfClass:NSButtonCell.class] ? ((NSButtonCell *)cell).attributedTitle : nil;
  [title enumerateAttribute:NSFontAttributeName inRange:NSMakeRange(0, title.length) options:0 usingBlock:^(NSFont *font, NSRange range, BOOL *stop) {
    if (font) {
      [fonts addObject:[NSString stringWithFormat:@"%@ %g", font.displayName, font.pointSize]];
    }
  }];
  if (!fonts.count && cell.font) {
    [fonts addObject:[NSString stringWithFormat:@"%@ %g", cell.font.displayName, cell.font.pointSize]];
  }
}
// SwiftUI tells the font only of some texts, not of a heading or the title of a button. A row is known by what is in it, if that is its name.
static NSString *FontOf(id e, NSString *name) {
  NSMutableArray *texts = [NSMutableArray array];
  NSMutableOrderedSet *fonts = [NSMutableOrderedSet orderedSet];
  if ([Text(e, NSAccessibilityRoleAttribute) isEqual:NSAccessibilityRowRole]) {
    AddFontsIn(e, texts, fonts);
    fonts = [[texts componentsJoinedByString:@", "] isEqual:name] ? fonts : nil;
  } else {
    AddFonts(e, texts, fonts);
    if (!fonts.count && [e isKindOfClass:NSCell.class]) {
      AddFontsOfCell(e, fonts);
    }
  }
  return fonts.count ? [fonts.array componentsJoinedByString:@", "] : @"unknown";
}

void SRMacInstallAX(JSValue *ax) {
  SRWatchReuse(@"NSCollectionView", @[ @"makeItemWithIdentifier:forIndexPath:" ]);
  ax[@"roles"] = @[ @"button", @"link", @"image", @"heading", @"text", @"textbox", @"searchbox", @"checkbox", @"switch", @"radio", @"tab", @"combobox", @"slider", @"spinbutton",
                    @"progressbar", @"disclosure", @"row", @"columnheader", @"menuitem", @"tooltip", @"element" ];
  ax[@"containers"] = @[ @"window", @"sheet", @"dialog", @"popover", @"toolbar", @"list", @"table", @"webView", @"menu", @"menubar", @"group" ];
  ax[@"ensure"] = ^BOOL(void) {
    return NO;
  };
  ax[@"bundleCount"] = ^double(void) {
    return 0;
  };
  ax[@"collect"] = ^JSValue *(BOOL behind) {
    return SRToJS(CollectWindows(behind));
  };
  // nothing(): why there are no elements, if it isn't up to them
  ax[@"nothing"] = ^NSString *(void) {
    return NSApp.hidden ? @"(the app is hidden)" : SRMacWindows().count ? nil : @"(no window is open)";
  };
  // refresh(source, done): asks the web pages that the last collect() came across what is on them, for the next one; false if there are none
  ax[@"refresh"] = ^BOOL(NSString *source, JSValue *done) {
    if (!gWebViews.count) {
      return NO;
    }
    SRMacWebRefresh(gWebViews.allObjects, source, SRInScript(^{
      [done callWithArguments:@[]];
    }));
    return YES;
  };
  ax[@"adopt"] = ^BOOL(NSString *ref, NSString *old) {
    return SRAdoptRef(ref, old);
  };
  // open(): the numbers of its windows, also of those behind a dialog that blocks them
  ax[@"open"] = ^JSValue *(void) {
    return SRToJS([SRMacWindows() valueForKey:@"windowNumber"]);
  };
  // raise(ref): the window of the element comes to the front if another one is there; whether it did
  ax[@"raise"] = ^BOOL(NSString *ref) {
    SRMacNothingCame(nil);
    return SRMacRaise(WindowOf(SRElementFor(ref)));
  };
  ax[@"isFront"] = ^BOOL(NSString *ref) {
    return !SRMacOpenMenu() && SRMacIsKey(SRElementFor(ref));
  };
  // close(ref): a click on the window's close button; false if it has none
  ax[@"close"] = ^BOOL(NSString *ref) {
    NSWindow *window = SRElementFor(ref);
    if (!(window.styleMask & NSWindowStyleMaskClosable)) {
      return NO;
    }
    SRMacNothingCame(nil);
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{   // the app may ask in an alert, which holds up the script
      [window performClose:nil];
    });
    return YES;
  };
  // resize(ref, width, height): as if the lower right corner were dragged, but the window stays on its display, as there is no picture of the
  // rest; false if the window can't be resized
  ax[@"resize"] = ^BOOL(NSString *ref, double width, double height) {
    NSWindow *window = SRElementFor(ref);
    if (!(window.styleMask & NSWindowStyleMaskResizable)) {
      return NO;
    }
    SRMacNothingCame(nil);
    NSRect display = (window.screen ?: NSScreen.mainScreen).frame;
    width = MIN(width, display.size.width);
    height = MIN(height, display.size.height);
    NSSize least = [window frameRectForContentRect:(NSRect){ .size = window.contentMinSize }].size, most = window.maxSize, all = window.contentMaxSize;
    NSSize size = NSMakeSize(MIN(MAX(width, MAX(least.width, window.minSize.width)), MIN(most.width, all.width)),
                             MIN(MAX(height, MAX(least.height, window.minSize.height)), MIN(most.height, all.height)));
    if ([window.delegate respondsToSelector:@selector(windowWillResize:toSize:)]) {
      size = [window.delegate windowWillResize:window toSize:size];
    }
    CGFloat x = MAX(MIN(window.frame.origin.x, NSMaxX(display) - size.width), display.origin.x);
    [window setFrame:NSMakeRect(x, MAX(NSMaxY(window.frame) - size.height, display.origin.y), size.width, size.height) display:YES];
    return YES;
  };
  ax[@"touchSize"] = ^id(void) {   // a pointer hits what a finger doesn't
    return nil;
  };
  ax[@"tapPoint"] = ^JSValue *(NSString *ref, CGRect seen) {
    id e = SRElementFor(ref);
    return SRToJS(e ? TapPoint(e, seen) : nil);
  };
  // font(ref, name): "unknown" if the app doesn't tell it, undefined if the element has no text
  ax[@"font"] = ^NSString *(NSString *ref, NSString *name) {
    id e = SRElementFor(ref);
    NSString *role = RoleOf(Text(e, NSAccessibilityRoleAttribute), Text(e, NSAccessibilitySubroleAttribute));
    BOOL textless = [@[ @"image", @"slider", @"progressbar", @"disclosure", @"element" ] containsObject:role];
    return textless ? nil : FontOf(e, name);
  };
  ax[@"scrollIntoView"] = ^BOOL(NSString *ref) {
    return ScrollIntoView(SRElementFor(ref));
  };
  // actions(ref, own): the names of its custom actions, of a row without those of what is merged into it if `own`
  ax[@"actions"] = ^(NSString *ref, BOOL own) {
    id e = SRElementFor(ref);
    return [(own ? OwnActions(e) : ActionsOf(e)) valueForKey:@"name"];
  };
  // act(ref, name): the one of that name
  ax[@"act"] = ^(NSString *ref, NSString *name) {
    NSAccessibilityCustomAction *action = [ActionsOf(SRElementFor(ref)) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"name == %@", name]].firstObject;
    SRMacNothingCame(nil);
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{   // it may hold up the script
      if (action.handler) {
        action.handler();
      } else {
        [NSApp sendAction:action.selector to:action.target from:action];
      }
    });
  };
  ax[@"activate"] = ^BOOL(NSString *ref) {
    return Do(SRElementFor(ref), NSAccessibilityPressAction, @selector(accessibilityPerformPress));
  };
  ax[@"adjust"] = ^(NSString *ref, BOOL up) {
    Do(SRElementFor(ref), up ? NSAccessibilityIncrementAction : NSAccessibilityDecrementAction,
       up ? @selector(accessibilityPerformIncrement) : @selector(accessibilityPerformDecrement));
  };
  // slider(ref): where it is between its least and its greatest value, 0 to 1; undefined for other elements
  ax[@"slider"] = ^JSValue *(NSString *ref) {
    double least, most;
    id e = SRElementFor(ref);
    return SRToJS(Range(e, &least, &most) ? @(([Get(e, NSAccessibilityValueAttribute) doubleValue] - least) / (most - least)) : nil);
  };
  ax[@"slide"] = ^(NSString *ref, double at) {
    SRMacNothingCame(nil);
    double least, most;
    id e = SRElementFor(ref);
    if (Range(e, &least, &most)) {
      NSNumber *value = @(least + at * (most - least));
      if ([e respondsToSelector:@selector(accessibilitySetValue:forAttribute:)]) {
        [e accessibilitySetValue:value forAttribute:NSAccessibilityValueAttribute];
      } else {
        [e setAccessibilityValue:value];
      }
    }
  };
  // pickDate(ref, text): why a date picker doesn't take text, or undefined
  ax[@"pickDate"] = ^JSValue *(NSString *ref, NSString *text) {
    SRMacNothingCame(nil);
    return SRToJS(PickDate(SRElementFor(ref), text));
  };
  ax[@"tree"] = ^NSString *(BOOL all) {
    gOrigin = SRMacBounds().origin;
    NSMutableString *out = [NSMutableString string];
    for (NSWindow *window in SRMacWindows()) {
      Dump(window, 0, all, out);
    }
    return out;
  };
}
