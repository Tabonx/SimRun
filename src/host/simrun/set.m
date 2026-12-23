// set.m — `simrun set` and `simrun run --set`. The app checks the keys and values (src/sim/shims/app/settings/settings.m).
#import "client.h"

static NSDictionary<NSString *, NSString *> *Changes(NSArray<NSString *> *pairs, NSString **problem) {
  NSMutableDictionary *changes = [NSMutableDictionary dictionary];
  for (NSString *pair in pairs) {
    NSRange eq = [pair rangeOfString:@"="];
    if (eq.location == NSNotFound || eq.location == 0 || [pair containsString:@"\n"]) {
      *problem = [NSString stringWithFormat:@"%@ isn't <setting>=<value>", pair];
      return nil;
    }
    changes[[pair substringToIndex:eq.location]] = [pair substringFromIndex:NSMaxRange(eq)];
  }
  return changes;
}

NSString *SettingsVariable(NSArray<NSString *> *pairs, NSString **problem) {
  return pairs && Changes(pairs, problem) ? [@"SIMRUN_SETTINGS=" stringByAppendingString:[pairs componentsJoinedByString:@"\n"]] : nil;
}

int Set(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, @{ @"-p": @"profile", @"--profile": @"profile" }, nil, 1, NSUIntegerMax, o, rest)) {
    return kUsage;
  }
  NSString *problem = nil, *script = gJSON ? @"app.settings()" : @"Object.entries(app.settings()).map(([k, v]) => `${k}=${v}`).sort().join('\\n')";
  NSDictionary *changes = Changes([rest subarrayWithRange:NSMakeRange(1, rest.count - 1)], &problem);
  if (problem) {
    return FailWith(Error(@"usage", @"%@", problem), nil);
  }
  if (changes.count) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:changes options:0 error:nil];
    script = [NSString stringWithFormat:@"await app.set(%@);", [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]];
  }
  NSMutableArray *eval = [@[ rest[0], script ] mutableCopy];
  [eval addObjectsFromArray:o[@"profile"] ? @[ @"-p", o[@"profile"] ] : @[]];
  [eval addObjectsFromArray:gJSON ? @[ @"--json" ] : @[]];
  return Eval(eval);
}
