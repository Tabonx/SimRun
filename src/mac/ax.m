// ax.m — the app's accessibility elements as scripts see them (native.ax, used by js/snapshot.js and js/locator.js).
//
// They are asked for in the app, by the method through which AppKit answers other apps. The functions of an accessibility client can't be
// used: while the Mac is locked they give the application in place of each of its windows.
//
// Each element becomes a record like that of an iOS app (src/sim/shims/app/script/ax.m), with two more fields: `depth`, how far it is
// indented below the elements before it, and `shortcut`, of a menu item. Its groups begin with the window that it is in.
#import "mac.h"
#include "script/script.h"

@interface NSObject (SRAccessibility)
- (id)_accessibilityValueForAttribute:(NSString *)attribute clientError:(NSInteger *)error;
- (NSArray<NSString *> *)_accessibilityAttributeNamesClientError:(NSInteger *)error;
@end

@interface NSMenuItem (SRShortcut)
- (NSString *)_unlocalizedKeyEquivalent;
- (NSEventModifierFlags)_unlocalizedKeyEquivalentModifierMask;
@end

@interface NSMenu (SROpen)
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
static void Found(NSMutableDictionary *record, id e) {
  BOOL lasts = [e isKindOfClass:NSView.class] || [e isKindOfClass:NSCell.class] || [e isKindOfClass:NSWindow.class] ||
               [NSBundle bundleForClass:[e class]] != [NSBundle bundleForClass:NSView.class];
  [gFound addObject:@[ lasts ? @"" : [@[ record[@"role"], record[@"name"], record[@"id"] ] componentsJoinedByString:@"\n"], e, record ]];
}
static void GiveRefs(NSWindow *window) {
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
static NSString *DateOf(NSDatePickerCell *picker) {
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
  return [format stringFromDate:picker.dateValue];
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
  Found(record, row);
  [out addObject:record];
  [out addObjectsFromArray:inside];
}

static void CollectTable(id table, NSArray *groups, CGRect clip, NSUInteger depth, NSMutableArray *out) {
  NSArray *rows = List(table, NSAccessibilityVisibleRowsAttribute);
  NSUInteger count = List(table, NSAccessibilityRowsAttribute).count;
  NSMutableDictionary *group = [@{ @"kind": List(table, NSAccessibilityColumnsAttribute).count > 1 ? @"table" : @"list" } mutableCopy];
  group[@"name"] = First(@[ Text(table, NSAccessibilityDescriptionAttribute), TitleOf(table) ]);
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
    Found(record, e);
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
      Found(record, e);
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
  CollectAll(children, kind ? [groups arrayByAddingObject:@{ @"kind": kind, @"name": name }] : groups, clip, depth, out);
}

// ---------------------------------------------------------------- menus
// In the names that app.press takes; not as the user's keyboard has it, on which a Mac's menus depend.
static NSString *ShortcutOf(NSMenuItem *item) {
  static NSDictionary *names;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    names = @{ @"\r": @"Enter", @"\e": @"Escape", @"\b": @"Backspace", @"\x7f": @"Backspace", @"\t": @"Tab", @" ": @"Space", @"\uF700": @"ArrowUp", @"\uF701": @"ArrowDown",
               @"\uF702": @"ArrowLeft", @"\uF703": @"ArrowRight", @"\uF728": @"Delete", @"\uF729": @"Home", @"\uF72B": @"End", @"\uF72C": @"PageUp", @"\uF72D": @"PageDown" };
  });
  NSString *key = item._unlocalizedKeyEquivalent;
  NSEventModifierFlags flags = item._unlocalizedKeyEquivalentModifierMask;
  if (!key.length || (flags & NSEventModifierFlagFunction)) {   // the globe key has no name
    return @"";
  }
  unichar c = [key characterAtIndex:0];
  NSString *name = names[key] ?: c >= NSF1FunctionKey && c <= NSF12FunctionKey ? [NSString stringWithFormat:@"F%d", c - NSF1FunctionKey + 1] : key.uppercaseString;
  if (!names[key] && [key rangeOfCharacterFromSet:NSCharacterSet.symbolCharacterSet].length && c > 0x7e) {   // of the dictation key
    return @"";
  }
  NSMutableArray *parts = [NSMutableArray array];
  if (flags & NSEventModifierFlagCommand) {
    [parts addObject:@"Meta"];
  }
  if (flags & NSEventModifierFlagControl) {
    [parts addObject:@"Control"];
  }
  if (flags & NSEventModifierFlagOption) {
    [parts addObject:@"Alt"];
  }
  if ((flags & NSEventModifierFlagShift) || ![key isEqual:key.lowercaseString]) {
    [parts addObject:@"Shift"];
  }
  [parts addObject:name];
  return [parts componentsJoinedByString:@"+"];
}

static NSDictionary *RecordOfItem(NSMenuItem *item, NSArray *groups, BOOL open) {
  CGRect frame = open ? Frame(item) : CGRectNull;
  BOOL shown = !CGRectIsNull(frame), named = item.identifier && ![item.identifier isEqual:NSStringFromSelector(item.action)];   // AppKit names it after what it does
  frame = shown ? frame : CGRectZero;
  return @{ @"ref": SRRefFor(item), @"role": @"menuitem", @"name": item.title, @"value": @"", @"id": named ? item.identifier : @"", @"traits": @[ @"AXMenuItem" ],
            @"selected": @((BOOL)(item.state != NSControlStateValueOff)), @"disabled": @((BOOL)!item.enabled), @"focused": @((BOOL)(open && item.highlighted)),
            @"frame": Box(frame), @"visible": @YES, @"visibleFrame": Box(frame), @"shortcut": ShortcutOf(item), @"groups": groups,
            @"tapPoint": shown ? @{ @"x": @(CGRectGetMidX(frame)), @"y": @(CGRectGetMidY(frame)) } : NSNull.null };
}

// The items of a menu that is open, or of one that the menu bar would open, with those of its submenus.
static void CollectMenu(NSMenu *menu, NSArray *groups, BOOL open, NSMutableArray *out) {
  if (!open) {   // what AppKit does before it opens one
    if ([menu.delegate respondsToSelector:@selector(menuNeedsUpdate:)]) {
      [menu.delegate menuNeedsUpdate:menu];
    }
    [menu update];
  }
  for (NSMenuItem *item in menu.itemArray) {
    if (item.hidden || item.separatorItem) {
      continue;
    }
    if (open || !item.submenu) {
      [out addObject:RecordOfItem(item, groups, open)];
    }
    if (item.submenu && (!open || !NSIsEmptyRect(item.submenu._boundsIfOpen))) {
      CollectMenu(item.submenu, [groups arrayByAddingObject:@{ @"kind": @"menu", @"name": item.title }], open, out);
    }
  }
}

static NSMenu *gOpenMenu;   // while it holds up everything else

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
  CGRect f = Frame(window);
  NSMutableArray *note = [NSMutableArray array];
  if (window == NSApp.keyWindow) {   // a popover says it is too
    [note addObject:@"key"];
  }
  if (!alone && [kind isEqual:@"window"]) {
    [note addObject:[NSString stringWithFormat:@"%gx%g at %g,%g", f.size.width, f.size.height, f.origin.x, f.origin.y]];
  }
  NSDictionary *group = @{ @"kind": kind, @"name": window.title ?: @"", @"window": @(window.windowNumber), @"note": [note componentsJoinedByString:@", "] };
  NSWindow *parent = window.sheetParent ?: [kind isEqual:@"popover"] ? window.parentWindow : nil;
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
  [record addEntriesFromDictionary:@{ @"role": @"window", @"name": window.title, @"value": @"", @"id": @"" }];
  Found(record, window);
  return record;
}

static NSArray *CollectWindows(BOOL behind) {
  NSArray<NSWindow *> *windows = SRMacWindows();
  gOrigin = SRMacBounds().origin;
  gFocused = Get(NSApp, NSAccessibilityFocusedUIElementAttribute);
  NSMutableArray *out = [NSMutableArray array];
  if (gOpenMenu) {
    CollectMenu(gOpenMenu, @[ @{ @"kind": @"menu" } ], YES, out);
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
  return out;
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
    gOpenMenu = nil;
  }];
  ax[@"roles"] = @[ @"button", @"link", @"image", @"heading", @"text", @"textbox", @"searchbox", @"checkbox", @"switch", @"radio", @"tab", @"combobox", @"slider", @"spinbutton",
                    @"progressbar", @"disclosure", @"row", @"columnheader", @"menuitem", @"window", @"element" ];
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
      CollectMenu(NSApp.mainMenu, @[], NO, out);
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
  ax[@"tree"] = ^NSString *(BOOL all) {
    gOrigin = SRMacBounds().origin;
    NSMutableString *out = [NSMutableString string];
    for (NSWindow *window in SRMacWindows()) {
      Dump(window, 0, all, out);
    }
    return out;
  };
}
