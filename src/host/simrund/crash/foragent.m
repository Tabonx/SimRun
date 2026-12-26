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

NSString *SRCrashForAgent(NSDictionary *run, NSDictionary *request, NSString *socket) {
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
  [lines addObject:[NSString stringWithFormat:@"%@ %@ in SimRun.\n", run[@"title"], exit[@"reason"]]];
  say(@"Reason", exit[@"why"]);
  say(@"Where", exit[@"where"]);
  say(@"Crash report", exit[@"report"] ?: @"macOS wrote none");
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
  say(@"Variables set for it", [[named sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]);
  NSString *server = socket ? [NSString stringWithFormat:@"SIMRUND_SOCKET='%@' ", socket] : @"";
  [lines addObject:[NSString stringWithFormat:@"\nThe values of arguments and variables are left out. This starts it again with all of them, and with the build now at that path:\n%@simrun relaunch %@",
                                              server, run[@"launchID"]]];
  return [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}
