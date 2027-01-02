// set.m — `skyroom set` and `skyroom run --set`. The app checks the keys and values (src/sim/shims/app/settings/settings.m).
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
  return pairs && Changes(pairs, problem) ? [pairs componentsJoinedByString:@"\n"] : nil;
}

static int Set(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSString *problem = nil, *script = gJSON ? @"app.settings()" : @"Object.entries(app.settings()).map(([k, v]) => `${k}=${v}`).sort().join('\\n')";
  NSDictionary *changes = Changes([rest subarrayWithRange:NSMakeRange(1, rest.count - 1)], &problem);
  if (problem) {
    return FailWith(Error(@"usage", @"%@", problem), nil);
  }
  if (changes.count) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:changes options:0 error:nil];
    script = [NSString stringWithFormat:@"return await app.set(%@);", [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]];
  }
  return Eval(o, [@[ rest[0], script ] mutableCopy]);
}
const Command SetCommand = {
  .name = @"set",
  .does = @"change appearance, text size, orientation, time zone, status bar and more",
  .synopsis = @"[options] <pid | app> [<key>=<value>...]",
  .help = @"Switch what the Simulator's menus and simctl ui do while the app runs, e.g. appearance=dark text-size=accessibility3 orientation=landscape-left posture=open (an iPhone Duo) time=9:41 animations=0.1 (ten times slower, or instant); =default undoes one, a wrong key prints them all. A macOS app has appearance. Without pairs: what is set.",
  .options = OPTIONS(PROFILE_OPTION),
  .least = 1,
  .most = kAny,
  .run = Set,
};
