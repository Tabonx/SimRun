// conditionrows.m — see conditionrows.h.
#import "conditionrows.h"

typedef NSDictionary<NSString *, NSString *> SRSettings;

static NSArray<NSString *> *TextSizes(void) {
  return @[ @"extra-small", @"small", @"medium", @"large", @"extra-large", @"extra-extra-large", @"extra-extra-extra-large", @"accessibility-medium",
            @"accessibility-large", @"accessibility-extra-large", @"accessibility-extra-extra-large", @"accessibility-extra-extra-extra-large" ];
}
static NSArray<NSString *> *TextSizeNames(void) {
  return @[ @"Extra small", @"Small", @"Medium", @"Large", @"Extra large", @"2× extra large", @"3× extra large", @"Accessibility 1", @"Accessibility 2",
            @"Accessibility 3", @"Accessibility 4", @"Accessibility 5" ];
}
static NSUInteger TextSize(SRSettings *settings) {
  NSString *size = settings[@"text-size"] ?: @"large";
  int accessibility = 0;
  return sscanf(size.UTF8String, "accessibility%d", &accessibility) == 1 ? 6 + (NSUInteger)accessibility : [TextSizes() indexOfObject:size];
}

static NSDictionary *Choice(NSString *title, BOOL on, NSDictionary *change) {
  return @{ @"title": title, @"on": @(on), @"change": change };
}
static NSDictionary *Set(NSString *key, NSString *value) {
  return @{ @"set": @{ key: value } };
}
static NSString *Words(NSString *key) {
  NSString *words = [key stringByReplacingOccurrencesOfString:@"-" withString:@" "];
  return [[words substringToIndex:1].uppercaseString stringByAppendingString:[words substringFromIndex:1]];
}

NSDictionary *SRConditionsAtDefault(SRSettings *settings) {
  NSMutableDictionary *all = [NSMutableDictionary dictionary];
  for (NSString *key in settings) {
    all[key] = @"default";
  }
  return @{ @"set": all };
}

// ---------------------------------------------------------------- rows for one setting
// `known`: values and what they are called, the default first. A value that isn't among them is a choice of its own.
static NSDictionary *Setting(NSString *section, NSString *name, NSString *key, SRSettings *settings, NSArray<NSArray<NSString *> *> *known, NSString *other, NSString *note) {
  NSString *value = settings[key];
  NSMutableArray *choices = [NSMutableArray array];
  NSString *shown = nil;
  for (NSArray<NSString *> *one in known) {
    BOOL first = one == known.firstObject, on = value ? [value isEqualToString:one[0]] : first;
    shown = on ? one[1] : shown;
    [choices addObject:Choice(one[1], on, Set(key, first ? @"default" : one[0]))];
  }
  if (!shown) {
    shown = value;
    [choices addObject:Choice(value, YES, Set(key, value))];
  }
  if (other) {
    [choices addObjectsFromArray:@[ @{}, Choice(@"Other…", NO, @{ @"ask": other }) ]];
  }
  if (note) {
    [choices addObjectsFromArray:@[ @{}, @{ @"title": note } ]];
  }
  return @{ @"section": section, @"name": name, @"value": shown, @"changed": @(value != nil), @"choices": choices, @"reset": Set(key, @"default") };
}

static NSDictionary *Orientation(SRSettings *settings, NSString *stays) {
  NSMutableDictionary *row = [Setting(@"Look", @"Orientation", @"orientation", settings,
      @[ @[ @"portrait", @"Portrait" ], @[ @"landscape-left", @"Landscape left" ], @[ @"landscape-right", @"Landscape right" ], @[ @"portrait-upside-down", @"Upside down" ] ], nil, nil) mutableCopy];
  if (stays.length && ![stays isEqualToString:settings[@"orientation"] ?: @"portrait"]) {   // the app tells it after the setting
    row[@"note"] = [@"this app stays in " stringByAppendingString:[stays stringByReplacingOccurrencesOfString:@"-" withString:@" "]];
  }
  return row;
}

static NSDictionary *Language(SRSettings *settings, NSArray<NSString *> *languages) {
  NSMutableArray *known = [NSMutableArray arrayWithObject:@[ @"", @"As the Mac" ]];
  for (NSString *language in languages) {
    if ([language isEqualToString:@"Base"]) {
      continue;
    }
    [known addObject:@[ language, [NSLocale.currentLocale localizedStringForLocaleIdentifier:language] ?: language ]];
  }
  NSString *value = settings[@"locale"];
  if (value && ![languages containsObject:value]) {
    [known addObject:@[ value, [NSLocale.currentLocale localizedStringForLocaleIdentifier:value] ?: value ]];
  }
  return Setting(@"Look", @"Language", @"locale", settings, known, @"locale", @"A change starts the app again");
}

static NSArray<NSArray<NSString *> *> *Switches(void) {
  return @[ @[ @"voiceover", @"VoiceOver" ], @[ @"increase-contrast", @"Increase Contrast" ], @[ @"reduce-motion", @"Reduce Motion" ],
            @[ @"reduce-transparency", @"Reduce Transparency" ], @[ @"bold-text", @"Bold Text" ], @[ @"button-shapes", @"Button Shapes" ],
            @[ @"on-off-labels", @"On/Off Labels" ], @[ @"differentiate-without-color", @"Differentiate Without Color" ] ];
}
static NSDictionary *Accessibility(SRSettings *settings) {
  NSMutableArray *choices = [NSMutableArray array], *on = [NSMutableArray array], *set = [NSMutableArray array];
  for (NSArray<NSString *> *one in Switches()) {
    BOOL isOn = [settings[one[0]] isEqualToString:@"on"];
    [choices addObject:Choice(one[1], isOn, Set(one[0], isOn ? @"default" : @"on"))];
    if (isOn) {
      [on addObject:one[1]];
    }
    if (settings[one[0]]) {
      [set addObject:one[0]];
    }
  }
  return @{ @"section": @"Look", @"name": @"Accessibility", @"value": on.count > 1 ? [NSString stringWithFormat:@"%lu on", (unsigned long)on.count] : on.firstObject ?: @"Off",
            @"changed": @(set.count > 0), @"choices": choices, @"reset": SRConditionsAtDefault([settings dictionaryWithValuesForKeys:set]) };
}

static NSDictionary *StatusBar(SRSettings *settings) {
  NSArray *keys = @[ @"status-bar", @"time", @"data-network", @"wifi-mode", @"wifi-bars", @"cellular-mode", @"cellular-bars", @"operator-name", @"battery-state",
                     @"battery-level" ];
  NSArray<NSArray *> *looks = @[
    @[ @"Live", @{} ], @[ @"9:41, full", @{ @"time": @"9:41", @"cellular-bars": @"4" } ], @[ @"Low battery", @{ @"battery-state": @"discharging", @"battery-level": @"10" } ],
    @[ @"No service", @{ @"data-network": @"hide", @"cellular-mode": @"failed" } ], @[ @"Hidden", @{ @"status-bar": @"off" } ]
  ];
  NSMutableDictionary *now = [NSMutableDictionary dictionary];
  for (NSString *key in keys) {
    now[key] = settings[key];
  }
  NSMutableArray *choices = [NSMutableArray array];
  NSString *shown = nil;
  for (NSArray *look in looks) {
    NSMutableDictionary *all = [SRConditionsAtDefault(now)[@"set"] mutableCopy];
    [all addEntriesFromDictionary:look[1]];
    BOOL on = [now isEqualToDictionary:look[1]];
    shown = on ? look[0] : shown;
    [choices addObject:Choice(look[0], on, @{ @"set": all })];
  }
  if (!shown) {
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *key in keys) {
      if (now[key]) {
        [parts addObject:[key isEqualToString:@"time"] ? now[key] : [NSString stringWithFormat:@"%@ %@", Words(key), now[key]]];
      }
    }
    shown = parts.count > 1 ? [NSString stringWithFormat:@"%@, %lu more", parts[0], (unsigned long)parts.count - 1] : parts[0];
    [choices addObject:@{ @"title": [parts componentsJoinedByString:@", "], @"on": @YES }];
  }
  [choices addObjectsFromArray:@[ @{}, Choice(@"Other Time…", NO, @{ @"ask": @"time" }) ]];
  return @{ @"section": @"World", @"name": @"Status bar", @"value": shown, @"changed": @(now.count > 0), @"choices": choices, @"reset": SRConditionsAtDefault(now) };
}

// ---------------------------------------------------------------- the others
static NSDictionary *Location(NSDictionary *location) {
  NSArray<NSArray *> *places = @[ @[ @"Prague", @50.0875, @14.4213 ], @[ @"London", @51.5074, @-0.1278 ], @[ @"New York", @40.7128, @-74.006 ],
                                  @[ @"San Francisco", @37.7749, @-122.4194 ], @[ @"Tokyo", @35.6762, @139.6503 ], @[ @"Sydney", @-33.8688, @151.2093 ] ];
  NSDictionary *none = @{ @"perform": @"location", @"args": @{} };
  NSMutableArray *choices = [NSMutableArray arrayWithObjects:Choice(@"None", !location, none), @{}, nil];
  NSString *shown = location ? nil : @"None";
  for (NSArray *place in places) {
    BOOL on = [location[@"latitude"] isEqual:place[1]] && [location[@"longitude"] isEqual:place[2]];
    shown = on ? place[0] : shown;
    [choices addObject:Choice(place[0], on, @{ @"perform": @"location", @"args": @{ @"latitude": place[1], @"longitude": place[2] } })];
  }
  if (!shown) {
    shown = location[@"route"] ? @"On a route" : [NSString stringWithFormat:@"%@, %@", location[@"latitude"], location[@"longitude"]];
    [choices addObject:@{ @"title": shown, @"on": @YES }];
  }
  [choices addObjectsFromArray:@[ @{}, Choice(@"Other…", NO, @{ @"ask": @"location" }) ]];
  return @{ @"section": @"World", @"name": @"Location", @"value": shown, @"changed": @(location != nil), @"choices": choices, @"reset": none,
            @"note": @"for all apps of this SkyRoom" };
}

static NSDictionary *AppDate(id running, id next) {
  running = running ?: NSNull.null;
  id date = next ?: running;
  BOOL now = date == NSNull.null, waits = next && ![next isEqual:running];
  NSString *shown = now ? @"Now" : [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle];
  NSMutableArray *choices = [NSMutableArray arrayWithObject:Choice(@"Now", now, @{ @"date": NSNull.null })];
  if (!now) {
    [choices addObject:Choice(shown, YES, @{ @"date": date })];
  }
  [choices addObjectsFromArray:@[ @{}, Choice(@"Choose…", NO, @{ @"ask": @"date" }) ]];
  NSMutableDictionary *row = [@{ @"section": @"World", @"name": @"App’s date", @"value": shown, @"changed": @(!now || waits), @"choices": choices,
                                 @"note": waits || now ? @"applies at the next launch" : @"when it was launched", @"relaunch": @(waits) } mutableCopy];
  row[@"reset"] = now ? nil : @{ @"date": NSNull.null };
  return row;
}

static NSDictionary *Permissions(NSDictionary<NSString *, NSString *> *rights) {
  NSMutableArray *choices = [NSMutableArray array];
  NSUInteger denied = 0, allowed = 0;
  for (NSString *service in [rights.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    NSString *right = rights[service];
    BOOL no = [right isEqualToString:@"denied"], yes = [@[ @"allowed", @"limited", @"write-only" ] containsObject:right];   // or only while in use, for location-always
    denied += no;
    allowed += yes;
    NSDictionary * (^act)(NSString *) = ^(NSString *action) {
      return @{ @"perform": @"privacy", @"args": @{ @"action": action, @"service": service } };
    };
    [choices addObject:@{ @"title": [NSString stringWithFormat:@"%@: %@", Words(service), right], @"on": @NO,
                          @"choices": @[ Choice(@"Allow", yes, act(@"grant")), Choice(@"Deny", no, act(@"revoke")), Choice(@"Ask Again", [right isEqualToString:@"not asked"], act(@"reset")) ] }];
  }
  if (rights) {
    [choices addObjectsFromArray:@[ @{}, Choice(@"Reset All", NO, @{ @"perform": @"privacy", @"args": @{ @"action": @"reset", @"service": @"all" } }) ]];
  }
  NSString *shown = denied ? [NSString stringWithFormat:@"%lu denied", (unsigned long)denied] : allowed ? [NSString stringWithFormat:@"%lu allowed", (unsigned long)allowed]
                  : rights ? @"Not asked" : @"Not known";
  return @{ @"section": @"World", @"name": @"Permissions", @"value": shown, @"changed": @NO, @"choices": choices,
            @"note": @"kept in this profile, location for all profiles" };
}

NSArray<NSDictionary *> *SRConditionRows(NSDictionary *conditions, NSArray<NSString *> *languages) {
  SRSettings *settings = conditions[@"settings"];
  NSMutableArray *rows = [NSMutableArray array];
  if (settings) {
    NSMutableArray *sizes = [NSMutableArray array];
    [TextSizes() enumerateObjectsUsingBlock:^(NSString *size, NSUInteger i, BOOL *stop) {
      [sizes addObject:Choice(TextSizeNames()[i], i == TextSize(settings), Set(@"text-size", [size isEqualToString:@"large"] ? @"default" : size))];
    }];
    [rows addObjectsFromArray:@[
      Setting(@"Look", SRAppearanceRow, @"appearance", settings, @[ @[ @"light", @"Light" ], @[ @"dark", @"Dark" ] ], nil, nil),
      @{ @"section": @"Look", @"name": SRTextSizeRow, @"value": TextSizeNames()[TextSize(settings)], @"changed": @(settings[@"text-size"] != nil), @"choices": sizes,
         @"reset": Set(@"text-size", @"default"), @"index": @(TextSize(settings)) },
      Orientation(settings, conditions[@"stays"]),
      Language(settings, languages),
      Setting(@"Look", @"Keyboard", @"keyboard", settings, @[ @[ @"hardware", @"Mac" ], @[ @"software", @"On screen" ] ], nil, nil),
      Setting(@"Look", @"Animations", @"animations", settings,
              @[ @[ @"1", @"Normal" ], @[ @"0.5", @"Half speed" ], @[ @"0.1", @"10 times slower" ], @[ @"instant", @"Instant" ] ], @"animations", nil),
      Accessibility(settings),
    ]];
    for (NSString *key in @[ @"layout-direction", @"springboard" ]) {   // only shown once a command has set it
      if (settings[key]) {
        NSArray *known = [key isEqualToString:@"springboard"] ? @[ @[ @"off", @"Off" ], @[ @"on", @"On" ] ] : @[ @[ @"", @"As the language" ], @[ @"ltr", @"Left to right" ], @[ @"rtl", @"Right to left" ] ];
        [rows addObject:Setting(@"Look", Words(key), key, settings, known, nil, nil)];
      }
    }
  }
  [rows addObjectsFromArray:@[ Location(conditions[@"location"]), AppDate(conditions[@"date"], conditions[@"next"]) ]];
  if (settings) {
    [rows addObjectsFromArray:@[
      Setting(@"World", @"Time zone", @"time-zone", settings,
              @[ @[ @"", conditions[@"timeZone"] ?: @"As the Mac" ], @[ @"UTC", @"UTC" ], @[ @"Europe/London", @"London" ], @[ @"Europe/Prague", @"Prague" ], @[ @"America/New_York", @"New York" ],
                 @[ @"America/Los_Angeles", @"Los Angeles" ], @[ @"Asia/Kolkata", @"Kolkata" ], @[ @"Asia/Tokyo", @"Tokyo" ], @[ @"Australia/Sydney", @"Sydney" ] ], @"time-zone", nil),
      StatusBar(settings)
    ]];
  }
  [rows addObject:Permissions(conditions[@"privacy"])];
  return rows;
}

NSDictionary *SRConditionStep(NSString *step, SRSettings *settings) {
  if ([step isEqualToString:@"dark"]) {
    return Set(@"appearance", [settings[@"appearance"] isEqualToString:@"dark"] ? @"default" : @"dark");
  }
  if ([step isEqualToString:@"slow"]) {
    return Set(@"animations", [settings[@"animations"] isEqualToString:@"0.1"] ? @"default" : @"0.1");
  }
  if ([step isEqualToString:@"larger"] || [step isEqualToString:@"smaller"]) {
    NSUInteger size = TextSize(settings) + ([step isEqualToString:@"larger"] ? 1 : -1);   // before the first is after the last
    return size < TextSizes().count ? Set(@"text-size", [TextSizes()[size] isEqualToString:@"large"] ? @"default" : TextSizes()[size]) : nil;
  }
  NSArray<NSString *> *turns = @[ @"portrait", @"landscape-left", @"portrait-upside-down", @"landscape-right" ];
  NSUInteger now = [turns indexOfObject:settings[@"orientation"] ?: @"portrait"];
  NSString *next = turns[(now + ([step isEqualToString:@"left"] ? 1 : 3)) % 4];
  return Set(@"orientation", next == turns[0] ? @"default" : next);
}
