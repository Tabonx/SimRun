// ax.m — the app's accessibility elements as scripts see them (native.ax, used by js/snapshot.js and js/locator.js).
//
// They are asked for in the app, by the method through which AppKit answers other apps. The functions of an accessibility client can't be
// used: while the Mac is locked they give the application in place of each of its windows.
//
// Each element becomes a record like that of an iOS app (src/sim/shims/app/script/ax.m), with two more fields: `depth`, how far it is
// indented below the elements before it, and `shortcut`, of a menu item. Its groups begin with the window that it is in.
#import "mac.h"
#include "script/script.h"
#import <objc/runtime.h>

@interface NSObject (SRAccessibility)
- (id)_accessibilityValueForAttribute:(NSString *)attribute clientError:(NSInteger *)error;
- (NSArray<NSString *> *)_accessibilityAttributeNamesClientError:(NSInteger *)error;
@end

@interface NSMenuItem (SRShortcut)
- (NSString *)_unlocalizedKeyEquivalent;
- (NSEventModifierFlags)_unlocalizedKeyEquivalentModifierMask;
@end

@interface NSMenu (SROpen)
- (void)highlightItem:(NSMenuItem *)item;
- (NSRect)_boundsIfOpen;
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

static NSDictionary *Box(CGRect r) {
  return @{ @"x": @(r.origin.x), @"y": @(r.origin.y), @"width": @(r.size.width), @"height": @(r.size.height) };
}
static CGRect Frame(id e) {
  NSValue *at = Get(e, NSAccessibilityPositionAttribute), *size = Get(e, NSAccessibilitySizeAttribute);
  if (![at isKindOfClass:NSValue.class] || ![size isKindOfClass:NSValue.class]) {
    return CGRectNull;
  }
  NSPoint p = at.pointValue;   // of the lower left corner, from the lower left one of the first screen
  NSSize s = size.sizeValue;
  return CGRectMake(p.x - gOrigin.x, NSMaxY(NSScreen.screens.firstObject.frame) - p.y - s.height - gOrigin.y, s.width, s.height);
}

// AppKit makes some elements anew each time it is asked, a row of a table for one, and lets go of them at once. They are kept until the next
// look at their window, in which one that looks the same goes on with the ref.
static NSMapTable<NSWindow *, NSArray<NSArray *> *> *gMade;   // [looks, element]
static NSMutableArray<NSArray *> *gFound;                     // in the window that is looked at: [looks, element, record]
static NSMutableArray<NSArray *> *gContainers;                // the same of what they are in
static void Found(NSMutableDictionary *record, id e, NSMutableArray *found) {
  BOOL lasts = [e isKindOfClass:NSView.class] || [e isKindOfClass:NSCell.class] || [e isKindOfClass:NSWindow.class] ||
               [NSBundle bundleForClass:[e class]] != [NSBundle bundleForClass:NSView.class];
  [found addObject:@[ lasts ? @"" : [@[ record[@"role"] ?: record[@"kind"], record[@"name"], record[@"id"] ?: @"" ] componentsJoinedByString:@"\n"], e, record ]];
}
static void GiveRefs(NSWindow *window) {
  [gFound addObjectsFromArray:gContainers];   // last, as a snapshot shows no refs of them
  NSHashTable *now = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
  for (NSArray *found in gFound) {
    [now addObject:found[1]];
  }
  NSMutableDictionary<NSString *, NSMutableArray *> *gone = [NSMutableDictionary dictionary];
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
    if ([found[0] length]) {
      [made addObject:@[ found[0], found[1] ]];
    }
  }
  [gMade setObject:made forKey:window];
}

// What a snapshot shows as the header of the elements in it.
static NSMutableDictionary *Group(id e, NSString *kind, NSString *name, CGRect clip) {
  CGRect frame = Frame(e), seen = CGRectIntersection(frame, clip);
  NSMutableDictionary *group = [@{ @"kind": kind, @"name": name, @"frame": Box(CGRectIsNull(frame) ? CGRectZero : frame),
                                   @"visibleFrame": Box(CGRectIsNull(seen) ? CGRectZero : seen) } mutableCopy];
  Found(group, e, gContainers);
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
  } else if ([role isEqual:@"button"] || [role isEqual:@"columnheader"]) {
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
  name = First(@[ name, Text(e, NSAccessibilityHelpAttribute) ]);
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
  CGRect frame = Frame(e), seen = CGRectIntersection(frame, clip);
  BOOL visible = !CGRectIsNull(seen) && seen.size.width >= 1 && seen.size.height >= 1;
  return [@{ @"role": role, @"name": name, @"value": value, @"id": identifier,
             @"traits": subrole.length ? @[ axRole, subrole ] : @[ axRole ], @"selected": @(selected), @"disabled": @(disabled), @"focused": @((BOOL)(e == gFocused)),
             @"frame": Box(CGRectIsNull(frame) ? CGRectZero : frame), @"visible": @(visible), @"visibleFrame": Box(visible ? seen : CGRectZero),
             @"tapPoint": visible ? @{ @"x": @(CGRectGetMidX(seen)), @"y": @(CGRectGetMidY(seen)) } : NSNull.null, @"groups": groups, @"depth": @(depth) } mutableCopy];
}

// ---------------------------------------------------------------- walking
static void Collect(id e, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out);

static void CollectAll(NSArray *elements, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out) {
  for (id e in elements) {
    Collect(e, groups, clip, depth, out);
  }
}

// A row is one element, named after its texts. What else is in it, and a text with an identifier of its own, is below it.
static void CollectRow(id row, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out) {
  NSMutableArray *inside = [NSMutableArray array], *texts = [NSMutableArray array], *names = [NSMutableArray array];
  CollectAll(List(row, NSAccessibilityChildrenAttribute), groups, clip, depth + 1, inside);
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
  NSMutableDictionary *record = Record(row, groups, clip, depth);
  if (identifiers.count == 1 && ![record[@"id"] length]) {
    record[@"id"] = identifiers.anyObject;
  }
  for (NSDictionary *r in texts) {
    if (identifiers.count == 1 || ![r[@"id"] length]) {
      [names addObject:r[@"name"]];
      if ([r[@"value"] length]) {
        [names addObject:r[@"value"]];
      }
      [inside removeObjectIdenticalTo:r];
    }
  }
  record[@"name"] = First(@[ [names componentsJoinedByString:@", "], record[@"name"] ]);
  for (NSMutableDictionary *r in inside) {
    r[@"groups"] = groups;
    if ([r[@"role"] isEqual:@"disclosure"]) {
      r[@"name"] = First(@[ r[@"name"], record[@"name"] ]);
      r[@"id"] = @"";   // the same in each row
    }
  }
  Found(record, row, gFound);
  [out addObject:record];
  [out addObjectsFromArray:inside];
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
  id header = Get(table, NSAccessibilityHeaderAttribute);
  if (header) {
    Collect(header, groups, clip, depth, out);
  }
  for (id row in rows) {
    BOOL outline = [Text(row, NSAccessibilitySubroleAttribute) isEqual:NSAccessibilityOutlineRowSubrole];
    CollectRow(row, groups, clip, depth + (outline ? [Get(row, NSAccessibilityDisclosureLevelAttribute) unsignedIntegerValue] : 0), out);
  }
}

static void Collect(id e, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out) {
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
    CollectRow(e, groups, clip, depth, out);
    return;
  }
  if ([role isEqual:NSAccessibilityOutlineRole] || [role isEqual:NSAccessibilityTableRole]) {
    CollectTable(e, groups, clip, depth, out);
    return;
  }
  Class webView = NSClassFromString(@"WKWebView");
  if (webView && [e isKindOfClass:webView]) {
    NSMutableDictionary *record = Record(e, groups, clip, depth);
    record[@"name"] = First(@[ record[@"name"], [e valueForKey:@"title"] ?: @"" ]);
    record[@"value"] = @"a web page, which isn't read in macOS apps so far";
    Found(record, e, gFound);
    [out addObject:record];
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
      Found(record, e, gFound);
      [out addObject:record];
    }
    CollectAll(children, groups, clip, depth + 1, out);
    return;
  }
  if ([role isEqual:NSAccessibilityScrollAreaRole]) {
    clip = CGRectIntersection(clip, Frame(e));
  }
  NSString *name = First(@[ Text(e, NSAccessibilityDescriptionAttribute), Text(e, NSAccessibilityTitleAttribute), TitleOf(e) ]);
  NSString *kind = [role isEqual:NSAccessibilityToolbarRole] ? @"toolbar" : [role isEqual:NSAccessibilityListRole] ? @"list" : name.length ? @"group" : nil;
  CollectAll(children, kind ? [groups arrayByAddingObject:Group(e, kind, name, clip)] : groups, clip, depth, out);
}

// ---------------------------------------------------------------- menus
// Not as the user's keyboard has it, on which a Mac's menus depend.
static NSString *ShortcutOf(NSMenuItem *item) {
  NSEventModifierFlags flags = item._unlocalizedKeyEquivalentModifierMask;
  return flags & NSEventModifierFlagFunction ? @"" : SRMacShortcut(item._unlocalizedKeyEquivalent, flags);   // the globe key has no name
}

static NSDictionary *RecordOfItem(NSMenuItem *item, NSArray *groups, BOOL open) {
  CGRect frame = open ? Frame(item) : CGRectNull;
  // AppKit names it after what it does
  BOOL shown = !CGRectIsNull(frame), named = item.identifier && ![item.identifier isEqual:NSStringFromSelector(item.action)] && ![item.identifier hasPrefix:@"_NS:"];
  frame = shown ? frame : CGRectZero;
  return @{ @"ref": SRRefFor(item), @"role": item.sectionHeader ? @"heading" : @"menuitem", @"name": item.title, @"value": @"", @"id": named ? item.identifier : @"", @"traits": @[ @"AXMenuItem" ],
            @"selected": @((BOOL)(item.state != NSControlStateValueOff)), @"disabled": @((BOOL)!item.enabled), @"focused": @((BOOL)(open && item.highlighted)),
            @"frame": Box(frame), @"visible": @YES, @"visibleFrame": Box(frame), @"shortcut": ShortcutOf(item), @"groups": groups,
            @"tapPoint": shown ? @{ @"x": @(CGRectGetMidX(frame)), @"y": @(CGRectGetMidY(frame)) } : NSNull.null };
}

// What AppKit does before it opens one. Whether it is open.
static BOOL Prepare(NSMenu *menu) {
  if (!NSIsEmptyRect(menu._boundsIfOpen)) {
    return YES;
  }
  if ([menu.delegate respondsToSelector:@selector(menuNeedsUpdate:)]) {
    [menu.delegate menuNeedsUpdate:menu];
  }
  [menu update];
  return NO;
}

NSMenuItem *SRMacItemWith(NSString *shortcut, NSMenu *menu, BOOL enabled) {
  Prepare(menu);
  for (NSMenuItem *item in menu.itemArray) {
    if (item.hidden && !item.allowsKeyEquivalentWhenHidden) {
      continue;
    }
    NSMenuItem *found = item.submenu ? SRMacItemWith(shortcut, item.submenu, enabled) : item.enabled == enabled && [ShortcutOf(item) isEqual:shortcut] ? item : nil;
    if (found) {
      return found;
    }
  }
  return nil;
}
// AppKit compares the characters: for it the "@" of Shift+2 isn't the "2" of an item that wants shift with it.
void SRMacTakeShortcuts(void) {
  Method method = class_getInstanceMethod(NSMenu.class, @selector(performKeyEquivalent:));
  BOOL (*perform)(id, SEL, NSEvent *) = (void *)method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^BOOL(NSMenu *menu, NSEvent *event) {
    NSString *key = event.type == NSEventTypeKeyDown ? SRMacShortcut(event.charactersIgnoringModifiers, event.modifierFlags) : @"none";
    NSMenuItem *item = SRMacItemWith(key, menu, YES);
    if (item) {
      [item.menu performActionForItemAtIndex:[item.menu indexOfItem:item]];
      return YES;
    }
    return !SRMacItemWith(key, menu, NO) && perform(menu, @selector(performKeyEquivalent:), event);   // which takes the key for a disabled one
  }));
}

static NSDictionary *GroupOfMenu(NSMenu *menu, NSString *title) {
  CGRect frame = CGRectZero;
  for (NSMenuItem *item in menu.itemArray) {
    CGRect f = NSIsEmptyRect(menu._boundsIfOpen) || item.hidden ? CGRectNull : Frame(item);
    frame = CGRectIsNull(f) ? frame : CGRectIsEmpty(frame) ? f : CGRectUnion(frame, f);
  }
  return @{ @"ref": SRRefFor(menu), @"kind": @"menu", @"name": title, @"frame": Box(frame), @"visibleFrame": Box(frame) };
}
// The items of a menu with those of its submenus, open or not.
static void CollectMenu(NSMenu *menu, NSArray *groups, NSMutableArray *out) {
  BOOL open = Prepare(menu);
  for (NSMenuItem *item in menu.itemArray) {
    if (item.hidden || item.separatorItem) {
      continue;
    }
    if (item.submenu) {
      CollectMenu(item.submenu, [groups arrayByAddingObject:GroupOfMenu(item.submenu, item.title)], out);
    } else {
      [out addObject:RecordOfItem(item, groups, open)];
    }
  }
}

static NSMenu *gOpenMenu;   // while it holds up everything else
NSMenu *SRMacOpenMenu(void) {
  return gOpenMenu;
}

// ---------------------------------------------------------------- windows
static NSString *KindOf(NSWindow *window) {
  if ([Text(window, NSAccessibilityRoleAttribute) isEqual:NSAccessibilityPopoverRole]) {
    return @"popover";
  }
  BOOL asks = [Text(window, NSAccessibilitySubroleAttribute) isEqual:NSAccessibilityDialogSubrole] || [window isKindOfClass:NSClassFromString(@"_NSAlertPanel")];
  return asks ? @"dialog" : window.sheetParent ? @"sheet" : @"window";
}

static NSArray *GroupsOf(NSWindow *window, BOOL alone) {
  NSString *kind = KindOf(window);
  NSMutableDictionary *group = Group(window, kind, window.title ?: @"", CGRectInfinite);
  CGRect f = Frame(window);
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

// One in which there is nothing else
static NSDictionary *WindowItself(NSWindow *window, NSArray *groups) {
  NSMutableDictionary *record = Record(window, [groups subarrayWithRange:NSMakeRange(0, groups.count - 1)], CGRectInfinite, 0);
  [record addEntriesFromDictionary:@{ @"role": KindOf(window), @"name": window.title, @"value": @"", @"id": @"" }];
  Found(record, window, gFound);
  return record;
}

static NSArray *CollectWindows(BOOL behind) {
  NSArray<NSWindow *> *windows = SRMacWindows();
  gOrigin = SRMacBounds().origin;
  gFocused = Get(NSApp, NSAccessibilityFocusedUIElementAttribute);
  NSMutableArray *out = [NSMutableArray array];
  if (gOpenMenu) {
    CollectMenu(gOpenMenu, @[ GroupOfMenu(gOpenMenu, @"") ], out);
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
        Collect(e, groups, Frame(window), 0, inside);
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
    around = CGRectUnion(around, Frame(window));
  }
  NSDictionary *bar = @{ @"ref": SRRefFor(NSStatusBar.systemStatusBar), @"kind": @"menubar", @"name": @"", @"frame": Box(around), @"visibleFrame": Box(around) };
  for (NSWindow *window in items) {
    gFound = [NSMutableArray array];
    gContainers = [NSMutableArray array];
    Collect(NSAccessibilityUnignoredDescendant(window.contentView), @[ bar ], Frame(window), 0, out);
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
  NSString *covered = nil, *role = RoleOf(Text(e, NSAccessibilityRoleAttribute), @"");
  CGFloat box = MIN(8 / MAX(seen.size.width, 1), 0.5);   // of a radio button or a checkbox: between it and its title SwiftUI takes no click
  box = ![@[ @"radio", @"checkbox" ] containsObject:role] ? 0.5 : NSApp.userInterfaceLayoutDirection == NSUserInterfaceLayoutDirectionRightToLeft ? 1 - box : box;
  for (NSValue *at in @[ @(CGPointMake(box, 0.5)), @(CGPointMake(0.5, 0.5)), @(CGPointMake(0.25, 0.5)), @(CGPointMake(0.75, 0.5)), @(CGPointMake(0.5, 0.25)), @(CGPointMake(0.5, 0.75)) ]) {
    CGPoint p = CGPointMake(seen.origin.x + at.pointValue.x * seen.size.width, seen.origin.y + at.pointValue.y * seen.size.height);
    NSString *cover = CoverAt(p, e);
    if (!cover) {
      return @{ @"x": @(p.x), @"y": @(p.y) };
    }
    covered = covered ?: cover;
  }
  return @{ @"covered": covered };
}

static BOOL ScrollIntoView(id e) {
  BOOL scrolled = NO;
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

static BOOL gChoosing;
BOOL SRMacIsChoosing(void) {
  return gChoosing;
}
// Not at once: what an item does may hold up the script, as an alert does, and an open menu has to be gone.
static void Choose(NSMenuItem *item) {
  SRMacNothingCame(nil);
  if (item.menu == gOpenMenu) {   // only the menu itself can tell a pop-up button what was chosen
    gChoosing = YES;   // until it has closed
    [gOpenMenu highlightItem:item];
    SRMacPressReturn();
    return;
  }
  gChoosing = YES;
  id target = item.target;
  SEL action = item.action;
  [gOpenMenu cancelTrackingWithoutAnimation];
  CFRunLoopPerformBlock(CFRunLoopGetMain(), (__bridge CFArrayRef)@[ NSDefaultRunLoopMode, NSModalPanelRunLoopMode ], ^{
    gChoosing = NO;
    if (item.menu) {
      [item.menu performActionForItemAtIndex:[item.menu indexOfItem:item]];
    } else {   // SwiftUI takes the items out of a menu that closes
      [NSApp sendAction:action to:target from:item];
    }
  });
}

static void Dump(id e, int depth, BOOL all, NSMutableString *out) {
  NSString *role = Text(e, NSAccessibilityRoleAttribute);
  NSArray *children = List(e, NSAccessibilityChildrenAttribute);
  if (all || !children.count) {
    CGRect f = Frame(e);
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

void SRMacInstallAX(JSValue *ax) {
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserverForName:NSMenuDidBeginTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    gOpenMenu = n.object;
  }];
  [center addObserverForName:NSMenuDidEndTrackingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    gChoosing = NO;
    gOpenMenu = nil;
  }];
  ax[@"roles"] = @[ @"button", @"link", @"image", @"heading", @"text", @"textbox", @"searchbox", @"checkbox", @"switch", @"radio", @"tab", @"combobox", @"slider", @"spinbutton",
                    @"progressbar", @"disclosure", @"row", @"columnheader", @"menuitem", @"element" ];
  ax[@"containers"] = @[ @"window", @"sheet", @"dialog", @"popover", @"toolbar", @"list", @"table", @"menu", @"menubar", @"group" ];
  ax[@"ensure"] = ^BOOL(void) {
    return NO;
  };
  ax[@"bundleCount"] = ^double(void) {
    return 0;
  };
  ax[@"collect"] = ^JSValue *(BOOL behind) {
    return SRToJS(CollectWindows(behind));
  };
  // menuBar(): the items of the menu bar, in the menus they are in
  ax[@"menuBar"] = ^JSValue *(void) {
    NSMutableArray *out = [NSMutableArray array];
    if (NSApp.mainMenu) {
      CollectMenu(NSApp.mainMenu, @[], out);
    }
    return SRToJS(out);
  };
  // nothing(): why there are no elements, if it isn't up to them
  ax[@"nothing"] = ^NSString *(void) {
    return NSApp.hidden ? @"(the app is hidden)" : SRMacWindows().count ? nil : @"(no window is open)";
  };
  ax[@"refresh"] = ^BOOL(void) {
    return NO;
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
    return !gOpenMenu && SRMacIsKey(SRElementFor(ref));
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
  ax[@"tapPoint"] = ^JSValue *(NSString *ref, CGRect seen) {
    id e = SRElementFor(ref);
    return SRToJS(e ? TapPoint(e, seen) : nil);
  };
  ax[@"scrollIntoView"] = ^BOOL(NSString *ref) {
    return ScrollIntoView(SRElementFor(ref));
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
  // choose(ref): what a click on an item of a menu does
  ax[@"choose"] = ^(NSString *ref) {
    Choose(SRElementFor(ref));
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
