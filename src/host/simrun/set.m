// set.m — see set.h. The app checks the keys and values (src/sim/shims/app/settings/settings.m).
#import "set.h"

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

NSArray<NSString *> *SetArguments(NSArray<NSString *> *arguments, NSString **problem) {
  NSMutableArray *eval = [NSMutableArray array], *pairs = [NSMutableArray array];
  for (NSUInteger i = 0; i < arguments.count; i++) {
    NSString *a = arguments[i];
    if (([a isEqualToString:@"-p"] || [a isEqualToString:@"--profile"]) && i + 1 < arguments.count) {
      [eval addObjectsFromArray:@[ a, arguments[++i] ]];
    } else if ([a hasPrefix:@"-"] || eval.count % 2 == 0) {
      [eval addObject:a];
    } else {
      [pairs addObject:a];
    }
  }
  if (eval.count % 2 == 0) {
    *problem = @"set needs an app";
    return nil;
  }
  NSDictionary *changes = Changes(pairs, problem);
  if (!changes) {
    return nil;
  }
  if (!changes.count) {
    return [eval arrayByAddingObject:@"Object.entries(app.settings()).map(([k, v]) => `${k}=${v}`).sort().join('\\n')"];
  }
  NSData *json = [NSJSONSerialization dataWithJSONObject:changes options:0 error:nil];
  return [eval arrayByAddingObject:[NSString stringWithFormat:@"await app.set(%@);", [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]]];
}

NSString *SetVariable(NSArray<NSString *> *pairs, NSString **problem) {
  return Changes(pairs, problem) ? [pairs componentsJoinedByString:@"\n"] ?: @"" : nil;
}
