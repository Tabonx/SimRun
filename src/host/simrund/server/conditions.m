// conditions.m — what an app runs under: `conditions` for a client, the inspector for a person, and what a person changes there or with
// the menus. All of that is done as for `simrun set` and the commands of docs/system.md.
#import "server.h"
#import "inspector/conditionrows.h"
#import "inspector/conditions.h"

static NSNumber *const kPatience = @15;   // seconds that a person waits for a busy app

static NSArray *Values(NSArray<NSString *> *env, NSString *name) {
  NSString *start = [name stringByAppendingString:@"="];
  NSMutableArray *values = [NSMutableArray array];
  for (NSString *variable in env) {
    if ([variable hasPrefix:start]) {
      [values addObject:[variable substringFromIndex:start.length]];
    }
  }
  return values;
}

@implementation SRServer (Conditions)
- (NSDictionary *)conditionsOf:(SRRequest *)r {
  NSMutableDictionary *d = [(r.session ?: r.endedSession).conditions mutableCopy] ?: [NSMutableDictionary dictionary];
  NSString *date = Values(r.env, @"CLOCK_DATE").lastObject;
  d[@"location"] = _simns[r.runtimeRoot.stringByStandardizingPath].location;
  d[@"date"] = date ? [NSDate dateWithTimeIntervalSince1970:date.doubleValue] : nil;
  d[@"state"] = d[@"state"] ?: @"foreground";
  return d;
}

- (void)conditionsRequest:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *err = nil;
  SRRequest *r = [self instanceToLookAt:SRString(d, @"instance") profile:SRString(d, @"profile") error:&err];
  if (!r) {
    [client finish:err];
    return;
  }
  [r.session readConditions:^{
    [client finish:[self conditionsOf:r]];
  }];
}

- (void)conditionsChanged:(NSNotification *)n {
  NSDictionary *location = n.userInfo[@"location"], *rights = n.userInfo[@"privacy"];
  SRRequest *teller = [_active filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"session == %@", n.object]].firstObject;
  if (location) {
    _simns[teller.runtimeRoot.stringByStandardizingPath].location = location.count ? location : nil;
  }
  for (SRRequest *r in rights && teller.bundleID ? _active : @[]) {
    if (r != teller && [r.bundleID isEqual:teller.bundleID] && [r.runtimeRoot isEqual:teller.runtimeRoot]) {
      [r.session shareLocationRights:rights];
    }
  }
  [self refreshInspectors];
}

- (NSDictionary *)requestAgain:(SRRequest *)r {
  NSDictionary<NSString *, NSString *> *settings = (r.session ?: r.endedSession).conditions[@"settings"];
  NSMutableDictionary *again = [r.request mutableCopy], *variables = [r.request[@"variables"] mutableCopy] ?: [NSMutableDictionary dictionary];
  void (^set)(NSString *, NSString *) = ^(NSString *name, NSString *value) {
    NSPredicate *others = [NSPredicate predicateWithFormat:@"NOT (SELF BEGINSWITH %@)", [name stringByAppendingString:@"="]];
    again[@"env"] = [again[@"env"] filteredArrayUsingPredicate:others];
    variables[name] = value;
  };
  if (settings) {
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *key in settings) {
      [lines addObject:[NSString stringWithFormat:@"%@=%@", key, settings[key]]];
    }
    set(@"SIMRUN_SETTINGS", lines.count ? [lines componentsJoinedByString:@"\n"] : nil);
  }
  if (r.nextDate) {
    set(@"CLOCK_DATE", r.nextDate == NSNull.null ? nil : [NSString stringWithFormat:@"%.0f", [r.nextDate timeIntervalSince1970]]);
  }
  again[@"variables"] = variables;
  again[@"asLaunched"] = [self requestAsLaunched:r];
  return again;
}
- (NSDictionary *)requestAsLaunched:(SRRequest *)r {
  return r.request[@"asLaunched"] ?: r.request;
}

// ---------------------------------------------------------------- the inspector
- (void)toggleInspectorOf:(SRRequest *)r {
  SRSession *s = r.session ?: r.endedSession;
  if (s.inspector) {
    s.inspector = nil;
    return;
  }
  SRConditionsView *view = [SRConditionsView new];
  [self show:r in:view];
  SRInspector *inspector = [[SRInspector alloc] initWithView:view title:@"Conditions"];
  __weak SRServer *weakSelf = self;
  __weak SRInspector *weakInspector = inspector;
  view.onChange = ^(NSDictionary *change) {   // its window can be that of a later run by then
    [weakSelf apply:change to:[weakSelf requestForWindow:weakInspector]];
  };
  s.inspector = inspector;
}
- (void)show:(SRRequest *)r in:(SRConditionsView *)view {
  NSMutableDictionary *conditions = [[self conditionsOf:r] mutableCopy];
  conditions[@"next"] = r.nextDate;
  conditions[@"timeZone"] = Values(r.env, @"TZ").lastObject;
  NSString *why = !r.session ? @"It has ended. This is how it was." : !r.session.takesScripts ? @"It takes no commands (SCRIPT_DISABLE), so nothing can be changed here."
                : !r.session.inControl ? @"An agent uses it. You can look, or take over to change something." : nil;
  [r.session readConditions:nil];
  [view show:conditions languages:r.appPath ? [NSBundle bundleWithPath:r.appPath].localizations : @[] why:why looking:r.session.takesScripts && !r.session.inControl];
}
- (void)refreshInspectors {
  for (SRRequest *r in self.requestsWithWindow) {
    SRInspector *inspector = (r.session ?: r.endedSession).inspector;
    if (inspector) {
      [self show:r in:(SRConditionsView *)inspector.view];
      [inspector place];
    }
  }
}

// ---------------------------------------------------------------- changes
- (void)apply:(NSDictionary *)change to:(SRRequest *)r {
  NSString *what = change[@"do"];
  if ([what isEqual:@"copy"]) {
    [self copyForAgentOf:r];
    return;
  }
  if ([what isEqual:@"takeover"]) {
    [r.session takeOver:nil];
    return;
  }
  if (!r.session.inControl || r.session.window.attachedSheet) {
    [self refreshInspectors];
    return;
  }
  if ([what isEqual:@"relaunch"]) {
    [self relaunchRun:r];
  } else if ([what isEqual:@"reset"]) {
    r.nextDate = Values(r.env, @"CLOCK_DATE").count ? NSNull.null : nil;
    [self apply:SRConditionsAtDefault(r.session.conditions[@"settings"]) to:r];
    [self refreshInspectors];
  } else if (change[@"date"]) {
    r.nextDate = change[@"date"];
    [self refreshInspectors];
  } else if (change[@"ask"]) {
    [self ask:change[@"ask"] for:r];
  } else if ([change[@"set"] count]) {
    NSString *settings = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:change[@"set"] options:0 error:nil] encoding:NSUTF8StringEncoding];
    [self evalRequest:@{ @"instance": r.launchID, @"timeout": kPatience, @"source": [NSString stringWithFormat:@"await app.set(%@)", settings] } client:[self personAt:r]];
  } else if (change[@"perform"]) {
    [self systemRequest:@{ @"instance": r.launchID, @"timeout": kPatience, @"name": change[@"perform"], @"args": change[@"args"] } client:[self personAt:r]];
  }
}
- (SRClient *)personAt:(SRRequest *)r {
  return [[SRClient alloc] initForPerson:^(NSDictionary *reply) {
    NSString *problem = reply[@"exception"] ? [reply[@"exception"] componentsSeparatedByString:@"\n"].firstObject : reply[@"error"];
    if (problem) {
      [self tell:[NSString stringWithFormat:[problem containsString:@"timed out"] ? @"%@ hasn’t answered in time" : @"%@ didn’t take it", r.title] why:[problem hasPrefix:@"Error: "] ? [problem substringFromIndex:7] : problem in:r.session];
    }
    NSDictionary *result = [NSJSONSerialization JSONObjectWithData:[SRString(reply, @"result") ?: @"{}" dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:nil];
    if ([result isKindOfClass:NSDictionary.class] && result[@"note"]) {
      [self tell:@"It arrived, but isn’t shown" why:result[@"note"] in:r.session];
    } else if ([result isKindOfClass:NSDictionary.class] && result[@"presented"] && ![result[@"presented"] count]) {
      [r.session say:@"In front it shows no push"];
    }
    [self refreshInspectors];
  }];
}
- (void)tell:(NSString *)what why:(NSString *)why in:(SRSession *)session {
  if (session.windowOpen && !session.window.attachedSheet) {
    NSAlert *al = [NSAlert new];
    al.messageText = what;
    al.informativeText = why;
    [al beginSheetModalForWindow:session.window completionHandler:nil];
  }
}

static NSDictionary *Place(NSString *text) {
  NSScanner *s = [NSScanner scannerWithString:text];
  double latitude, longitude;
  return [s scanDouble:&latitude] && [s scanString:@"," intoString:NULL] && [s scanDouble:&longitude] && s.atEnd
      ? @{ @"latitude": @(latitude), @"longitude": @(longitude) } : nil;
}
// What a text typed for `what` asks for, or nil.
static NSDictionary *Typed(NSString *what, NSString *text) {
  text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if ([what isEqual:@"url"]) {
    return [NSURL URLWithString:text].scheme ? @{ @"perform": @"openurl", @"args": @{ @"url": text } } : nil;
  }
  if ([what isEqual:@"push"]) {
    id payload = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    return [payload isKindOfClass:NSDictionary.class] ? @{ @"perform": @"push", @"args": @{ @"payload": payload } } : nil;
  }
  if ([what isEqual:@"location"]) {
    return Place(text) ? @{ @"perform": @"location", @"args": Place(text) } : nil;
  }
  return text.length ? @{ @"set": @{ what: text } } : nil;   // the app says what is wrong with it
}

- (void)ask:(NSString *)what for:(SRRequest *)r {
  NSArray<NSString *> *words = @{   // title, button, what it takes, an example
    @"url": @[ @"Open a URL in the app", @"Open", @"A link the app opens, with its scheme.", @"https://example.com/item/42" ],
    @"push": @[ @"Send the app a push notification", @"Send", @"Its payload, as JSON.", @"{\n  \"aps\": {\n    \"alert\": { \"title\": \"Title\", \"body\": \"Text\" }\n  }\n}" ],
    @"location": @[ @"Location for all apps of this SimRun", @"Set", @"Latitude and longitude, as in 50.0875, 14.4213.", @"50.0875, 14.4213" ],
    @"date": @[ @"The app’s date", @"Choose", @"It applies when the app is launched again.", @"" ],
    @"time": @[ @"Time in the status bar", @"Set", @"Hours and minutes. The app’s own date doesn’t change.", @"9:41" ],
    @"locale": @[ @"Language and region", @"Set", @"A locale, as in cs_CZ or ar_EG. The app starts again.", @"cs_CZ" ],
    @"time-zone": @[ @"Time zone", @"Set", @"Its name, as in Europe/Prague.", @"Europe/Prague" ],
  }[what];
  NSAlert *al = [NSAlert new];
  al.messageText = words[0];
  al.informativeText = words[2];
  [al addButtonWithTitle:words[1]];
  [al addButtonWithTitle:@"Cancel"];
  id field;
  if ([what isEqual:@"date"]) {
    NSDatePicker *picker = [[NSDatePicker alloc] initWithFrame:NSMakeRect(0, 0, 230, 24)];
    picker.datePickerElements = NSDatePickerElementFlagYearMonthDay | NSDatePickerElementFlagHourMinute;
    picker.dateValue = [r.nextDate isKindOfClass:NSDate.class] ? r.nextDate : [self conditionsOf:r][@"date"] ?: [NSDate date];
    al.accessoryView = field = picker;
  } else if ([what isEqual:@"push"]) {
    NSScrollView *scroll = [NSTextView scrollableTextView];
    scroll.frame = NSMakeRect(0, 0, 280, 140);
    NSTextView *view = scroll.documentView;
    view.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    view.automaticQuoteSubstitutionEnabled = NO;
    view.string = words[3];
    al.accessoryView = scroll;
    field = view;
  } else {
    NSTextField *text = [NSTextField textFieldWithString:@""];
    text.frame = NSMakeRect(0, 0, 280, 24);
    text.placeholderString = words[3];
    al.accessoryView = field = text;
  }
  [field setAccessibilityLabel:words[0]];
  al.window.initialFirstResponder = field;
  [al beginSheetModalForWindow:r.session.window completionHandler:^(NSModalResponse response) {
    if (response != NSAlertFirstButtonReturn) {
      return;
    }
    NSString *text = [field isKindOfClass:NSTextView.class] ? [field string] : [field isKindOfClass:NSTextField.class] ? [field stringValue] : nil;
    NSDictionary *change = text ? Typed(what, text) : @{ @"date": [field dateValue] };
    dispatch_async(dispatch_get_main_queue(), ^{   // the sheet has gone then
      if (change) {
        [self apply:change to:r];
      } else {
        [self tell:@"Nothing was changed" why:words[2] in:r.session];
      }
    });
  }];
}

// ---------------------------------------------------------------- the menus
- (void)addConditionsTo:(NSMenu *)menu {
  NSMenu *all = [[NSMenu alloc] initWithTitle:@"Conditions"];
  NSString *up = [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey], *down = [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey];
  NSString *left = [NSString stringWithFormat:@"%C", (unichar)NSLeftArrowFunctionKey], *right = [NSString stringWithFormat:@"%C", (unichar)NSRightArrowFunctionKey];
  for (NSArray *one in @[
         @[ @"Dark Appearance", @{ @"step": @"dark" }, @"a" ], @[ @"Larger Text", @{ @"step": @"larger" }, up ], @[ @"Smaller Text", @{ @"step": @"smaller" }, down ],
         @[ @"Rotate Left", @{ @"step": @"left" }, left ], @[ @"Rotate Right", @{ @"step": @"right" }, right ], @[],
         @[ @"Go to Background", @{ @"perform": @"background", @"args": @{} }, @"" ], @[ @"Bring to Front", @{ @"perform": @"foreground", @"args": @{} }, @"" ],
         @[ @"Lock", @{ @"perform": @"lock", @"args": @{} }, @"" ], @[ @"Memory Warning", @{ @"perform": @"memory-warning", @"args": @{} }, @"" ],
         @[ @"Open URL…", @{ @"ask": @"url" }, @"" ], @[ @"Send Push…", @{ @"ask": @"push" }, @"" ], @[], @[ @"Reset Run", @{ @"do": @"reset" }, @"" ]
       ]) {
    if (one.count) {
      [self addItem:one[0] action:@selector(changeConditions:) key:one[2] to:all];
      all.itemArray.lastObject.representedObject = one[1];
    } else {
      [all addItem:NSMenuItem.separatorItem];
    }
  }
  [menu addItemWithTitle:@"Conditions" action:nil keyEquivalent:@""].submenu = all;
}
- (BOOL)validateConditions:(NSMenuItem *)item of:(SRRequest *)r {
  NSDictionary *change = item.representedObject, *settings = r.session.conditions[@"settings"];
  NSString *state = r.session.conditions[@"state"] ?: @"foreground", *operation = change[@"perform"];
  if ([change[@"step"] isEqual:@"dark"]) {
    item.state = [settings[@"appearance"] isEqual:@"dark"] ? NSControlStateValueOn : NSControlStateValueOff;
  }
  if ([operation isEqual:@"foreground"]) {
    item.title = [state isEqual:@"locked"] ? @"Unlock" : @"Bring to Front";
  }
  return r.session.takesScripts && (change[@"step"] ? settings && SRConditionStep(change[@"step"], settings) : [operation isEqual:@"background"] ? [state isEqual:@"foreground"]
                                    : [operation isEqual:@"foreground"] ? ![state isEqual:@"foreground"] : [operation isEqual:@"lock"] ? ![state isEqual:@"locked"] : YES);
}
- (void)changeConditions:(NSMenuItem *)item {
  SRRequest *r = [self requestFor:item];
  NSDictionary *change = item.representedObject;
  [self apply:change[@"step"] ? SRConditionStep(change[@"step"], r.session.conditions[@"settings"]) : change to:r];
}
- (void)toggleInspector:(id)s {
  [self toggleInspectorOf:[self requestFor:s]];
}
- (void)showConditions:(id)s {
  SRRequest *r = [self requestFor:s];
  if (!(r.session ?: r.endedSession).inspector) {
    [self toggleInspectorOf:r];
  }
}
@end
