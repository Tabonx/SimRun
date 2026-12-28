// foragent.m — see foragent.h.
#import "foragent.h"

static NSString *Arguments(NSArray<NSString *> *arguments) {
  NSMutableArray *shown = [NSMutableArray array];
  for (NSString *argument in arguments) {
    NSString *name = [argument componentsSeparatedByString:@"="].firstObject;
    BOOL option = [argument hasPrefix:@"-"] && [name rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location == NSNotFound;
    [shown addObject:!option ? @"…" : name.length < argument.length ? [name stringByAppendingString:@"=…"] : name];
  }
  return [shown componentsJoinedByString:@" "];
}

static NSString *Quoted(NSString *word) {
  NSMutableCharacterSet *plain = [NSMutableCharacterSet characterSetWithCharactersInString:@"-_./:,=+"];
  [plain addCharactersInRange:NSMakeRange('0', 10)];
  [plain addCharactersInRange:NSMakeRange('A', 26)];
  [plain addCharactersInRange:NSMakeRange('a', 26)];
  BOOL safe = word.length && [word rangeOfCharacterFromSet:plain.invertedSet].location == NSNotFound;
  return safe ? word : [NSString stringWithFormat:@"'%@'", [word stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

// The commands after which another run is as this one, one a line.
static NSArray<NSString *> *Commands(NSDictionary *run, NSDictionary *conditions) {
  NSMutableArray<NSString *> *commands = [NSMutableArray array];
  NSString *app = Quoted(run[@"bundleID"] ?: run[@"title"]), *profile = [@"-p " stringByAppendingString:Quoted(run[@"profile"] ?: @"default")];
  NSDictionary<NSString *, NSString *> *settings = conditions[@"settings"], *rights = conditions[@"privacy"];
  if (settings.count) {
    NSMutableArray *pairs = [NSMutableArray array];
    for (NSString *key in [settings.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
      [pairs addObject:Quoted([NSString stringWithFormat:@"%@=%@", key, settings[key]])];
    }
    [commands addObject:[NSString stringWithFormat:@"set %@ %@ %@", app, profile, [pairs componentsJoinedByString:@" "]]];
  }
  NSDictionary *location = conditions[@"location"], *known = @{ @"allowed": @"grant", @"denied": @"revoke" };
  NSString * (^place)(NSDictionary *) = ^(NSDictionary *point) {
    return [NSString stringWithFormat:@"%@,%@", point[@"latitude"], point[@"longitude"]];
  };
  if (location) {
    NSMutableArray *places = [NSMutableArray array];
    for (NSDictionary *point in location[@"route"] ?: @[ location ]) {
      [places addObject:place(point)];
    }
    [commands addObject:[NSString stringWithFormat:@"location %@ %@ %@ %@%@   # for all apps of this SimRun", app, profile, location[@"route"] ? @"start" : @"set",
                                                   [places componentsJoinedByString:@" "], location[@"speed"] && location[@"route"] ? [NSString stringWithFormat:@" --speed %@", location[@"speed"]] : @""]];
  }
  for (NSString *service in [rights.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    if (known[rights[service]]) {
      [commands addObject:[NSString stringWithFormat:@"privacy %@ %@ %@ %@   # %@", app, profile, known[rights[service]], service,
                                                     [service hasPrefix:@"location"] ? @"kept, for all profiles" : @"kept in this profile"]];
    }
  }
  return commands;
}

NSString *SRRunForAgent(NSDictionary *run, NSDictionary *request, NSDictionary *conditions, NSString *simrun) {
  NSDictionary *exit = run[@"exit"];
  NSArray<NSString *> *argv = request[@"argv"];
  NSArray *named = [request[@"named"] ?: @[] arrayByAddingObjectsFromArray:[request[@"variables"] allKeys] ?: @[]];
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  void (^say)(NSString *, NSString *) = ^(NSString *what, NSString *text) {
    if (text.length) {
      [lines addObject:[NSString stringWithFormat:@"%@: %@", what, text]];
    }
  };
  NSString * (^date)(NSDate *) = ^NSString *(NSDate *d) {
    return d ? [NSDateFormatter localizedStringFromDate:d dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterMediumStyle] : nil;
  };
  [lines addObject:[NSString stringWithFormat:@"%@ %@ in SimRun.\n", run[@"title"], exit[@"reason"] ?: @"runs"]];
  say(@"Reason", exit[@"why"]);
  say(@"Where", exit[@"where"]);
  say(@"Crash report", exit[@"report"] ?: [run[@"crashed"] boolValue] ? @"macOS wrote none" : nil);
  say(@"App", run[@"bundleID"] ?: run[@"title"]);
  NSString *built = date(run[@"built"]);
  say(@"Build", [run[@"app"] ?: run[@"executable"] stringByAppendingString:built ? [@", built " stringByAppendingString:built] : @""]);
  NSString *branch = run[@"branch"] ? [@", branch " stringByAppendingString:run[@"branch"]] : @"";
  say(@"Run from", [run[@"cwd"] ?: run[@"repository"] stringByAppendingString:branch]);
  say(@"Profile", run[@"profile"] ?: @"default");
  say(@"Device", [@[ run[@"device"] ?: @"default", run[@"runtime"] ?: @"" ] componentsJoinedByString:@", "]);
  say(@"Launched without a window", [request[@"headless"] boolValue] ? @"yes" : nil);
  say(@"Files for its pickers", [request[@"pick"] componentsJoinedByString:@", "]);
  say(@"Launched to", request[@"launch"][@"name"]);
  say(@"Arguments", argv.count > 1 ? Arguments([argv subarrayWithRange:NSMakeRange(1, argv.count - 1)]) : nil);
  named = [named filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT (SELF IN %@)", @[ @"SIMRUN_SETTINGS", @"CLOCK_DATE" ]]];   // see below
  say(@"Variables set for it", [[named sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]);
  NSDateFormatter *utc = [NSDateFormatter new];
  utc.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
  utc.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
  utc.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
  say(@"The app’s date when it was launched", conditions[@"date"] ? [NSString stringWithFormat:@"%@ run --date %@", simrun, [utc stringFromDate:conditions[@"date"]]] : nil);
  NSArray<NSString *> *commands = Commands(run, conditions);
  if (commands.count) {
    [lines addObject:@"\nIt runs under these conditions. In another run of it, these commands set them:"];
    for (NSString *command in commands) {
      [lines addObject:[NSString stringWithFormat:@"%@ %@", simrun, command]];
    }
  }
  if (!exit) {
    [lines addObject:[NSString stringWithFormat:@"\nThis shows it:\n%@ show %@", simrun, run[@"launchID"]]];
  }
  [lines addObject:[NSString stringWithFormat:@"\nThe values of arguments and variables are left out. This starts it again as it was first launched, with all of them, and with the build now at that path:\n%@ relaunch %@",
                                              simrun, run[@"launchID"]]];
  if (![simrun isEqual:@"simrun"]) {
    [lines addObject:[NSString stringWithFormat:@"\nIt runs in another SimRun than yours, so begin every command for it with: %@", simrun]];
  }
  return [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}
