// state.m — `simrun state`: saving an app's data under a name, and going back to it (docs/determinism.md).
#import "client.h"

static NSDictionary *StateJSON(NSDictionary *s) {
  return @{ @"id": s[@"id"], @"name": s[@"name"], @"profile": s[@"profile"], @"savedAt": [NSISO8601DateFormatter stringFromDate:s[@"savedAt"]
      timeZone:[NSTimeZone timeZoneForSecondsFromGMT:0] formatOptions:NSISO8601DateFormatWithInternetDateTime] };
}

NSDictionary *StateRequest(NSString *what, NSString *app, NSString *name, NSString *profile) {
  NSMutableDictionary *req = [@{ @"action": @"state", @"do": what } mutableCopy];
  if (app) {
    BOOL path = [app containsString:@"/"] || [NSFileManager.defaultManager fileExistsAtPath:app];
    req[@"app"] = path ? AbsolutePath(app) : app;
  }
  req[@"name"] = name;
  req[@"profile"] = profile;
  return req;
}

int State(NSArray<NSString *> *args) {
  NSString *what = args.firstObject;
  BOOL list = [what isEqualToString:@"list"], restore = [what isEqualToString:@"restore"];
  if (!list && !restore && ![@[ @"save", @"delete" ] containsObject:what ?: @""]) {
    gJSON = [args containsObject:@"--json"];
    return Usage();
  }
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  NSMutableDictionary *names = [NSMutableDictionary dictionary];
  if (restore || [what isEqualToString:@"save"]) {
    [names addEntriesFromDictionary:@{ @"-p": @"profile", @"--profile": @"profile" }];
  }
  if (restore) {
    names[@"--relaunch"] = @"relaunch";
  }
  if (!Parse([args subarrayWithRange:NSMakeRange(1, args.count - 1)], names, @[ @"--relaunch" ], list ? 0 : 2, list ? 1 : 2, o, rest)) {
    return kUsage;
  }
  NSString *app = rest.firstObject, *name = list ? nil : rest[1];
  NSDictionary *reply = Request(StateRequest(what, app, name, o[@"profile"]), YES);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (o[@"relaunch"]) {
    return RelaunchApp(reply[@"id"], reply[@"profile"]);
  }
  if (list) {
    NSMutableArray *states = [NSMutableArray array];
    NSMutableArray *rows = [NSMutableArray arrayWithObject:@[ @"APP", @"STATE", @"PROFILE", @"SAVED" ]];
    for (NSDictionary *s in reply[@"states"]) {
      NSDictionary *state = StateJSON(s);
      [states addObject:state];
      [rows addObject:@[ state[@"id"], state[@"name"], state[@"profile"], state[@"savedAt"] ]];
    }
    if (gJSON) {
      PrintJSON(@{ @"states": states });
    } else if (states.count) {
      PrintTable(rows);
    }
    return kOK;
  }
  if (gJSON) {
    PrintJSON(StateJSON(reply));
    return kOK;
  }
  NSDictionary *done = @{ @"save": @"saved %@'s data (profile %@) as %@", @"restore": @"%@'s data (profile %@) is as in %@ again",
                          @"delete": @"deleted a state of %@ (from profile %@): %@" };
  Print([NSString stringWithFormat:done[what], reply[@"id"], reply[@"profile"], reply[@"name"]]);
  return kOK;
}
