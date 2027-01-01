// lookup.m — which run a command means (server.h).
#import "server.h"

@implementation SRServer (Lookup)
// "Showcase (pid 12), Showcase (pid 14, profile dark)"
static NSString *Named(NSArray<SRRequest *> *apps) {
  NSMutableArray *names = [NSMutableArray array];
  for (SRRequest *r in apps) {
    [names addObject:[NSString stringWithFormat:r.profile ? @"%@ (pid %d, profile %@)" : @"%@ (pid %d)", r.title, r.pid, r.profile]];
  }
  return [names componentsJoinedByString:@", "];
}

// Those among `runs` that `spec` names: a pid, a launch ID, or an app (its name, bundle ID, executable name or path); in `profile`
// if one is given ("default" too).
static NSArray<SRRequest *> *Matching(NSString *spec, NSString *profile, NSArray<SRRequest *> *runs) {
  BOOL byPid = [spec rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
  NSString *want = [SREnvironment normalizedProfile:profile];
  NSMutableArray<SRRequest *> *found = [NSMutableArray array];
  for (SRRequest *r in spec ? runs : @[]) {
    if (profile && ![SREnvironment profile:r.profile isProfile:want]) {
      continue;
    }
    NSString *exe = r.argv.firstObject;
    BOOL match = byPid ? r.pid == spec.intValue
                       : [r.launchID isEqualToString:spec] || [r.identifier isEqualToString:spec] || [r.title caseInsensitiveCompare:spec] == NSOrderedSame ||
                         (r.bundleID && [r.bundleID caseInsensitiveCompare:spec] == NSOrderedSame) ||
                         [exe.lastPathComponent isEqualToString:spec] || [exe isEqualToString:spec] || [r.appPath isEqualToString:spec.stringByStandardizingPath];
    if (match) {
      [found addObject:r];
    }
  }
  return found;
}

- (NSArray<SRRequest *> *)runsNamed:(NSString *)spec {
  return Matching(spec, nil, [_runs.running arrayByAddingObjectsFromArray:_runs.ended]);
}
- (NSSet<NSString *> *)identifiersRunningAs:(NSString *)spec profile:(NSString *)profile {
  return [NSSet setWithArray:[Matching(spec, profile, _runs.running) valueForKey:@"identifier"]];
}
- (SRRequest *)runWithID:(NSString *)launchID {
  for (SRRequest *r in [_runs.running arrayByAddingObjectsFromArray:_runs.ended]) {
    if ([r.launchID isEqual:launchID]) {
      return r;
    }
  }
  return nil;
}

- (SRRequest *)instanceFor:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *err = nil;
  SRRequest *r = [self instanceFor:d client:client error:&err];
  if (!r) {
    [client finish:err];
  }
  return r;
}
- (SRRequest *)instanceFor:(NSDictionary *)d client:(SRClient *)client error:(NSDictionary **)err {
  SRRequest *r = [self instanceToLookAt:SRString(d, @"instance") profile:SRString(d, @"profile") error:err];
  if (client.isPerson) {
    [r.session used];
  } else {
    [r askedFor];
  }
  return r;
}
- (SRRequest *)instanceToLookAt:(NSString *)spec profile:(NSString *)profile error:(NSDictionary **)err {
  return [self instanceToLookAt:spec profile:profile ended:NULL error:err];
}
- (SRRequest *)instanceToLookAt:(NSString *)spec profile:(NSString *)profile ended:(SRRequest **)ended error:(NSDictionary **)err {
  NSArray<SRRequest *> *running = _runs.running, *found = Matching(spec, profile, running);
  SRRequest *last = found.count ? nil : Matching(spec, profile, _runs.ended).lastObject;
  if (ended) {
    *ended = last;
  }
  if (found.count == 1) {
    return found[0];
  }
  NSString *where = profile ? [NSString stringWithFormat:@" in profile %@", [SREnvironment normalizedProfile:profile] ?: @"default"] : @"";
  NSDictionary *why;
  if (!spec) {
    why = SRError(@"usage", @"Which app? Give a pid or an app (skyroom list shows them)");
  } else if (found.count) {
    why = SRError(@"ambiguous_app", @"%@ is running %lu times%@: %@. Give a pid%@", spec, (unsigned long)found.count, where,
                  Named(found), profile ? @"" : @" or --profile");
  } else if (last) {
    NSMutableDictionary *d = [[self describeExit:last] mutableCopy];
    [d addEntriesFromDictionary:SRError(@"app_exited", @"%@ isn't running: it %@. `skyroom relaunch %d` starts it again", last.title, d[@"exit"][@"reason"], last.pid)];
    why = d;
  } else {
    why = SRError(@"no_such_app", @"No running app matches \"%@\"%@. %@", spec, where,
                  running.count ? [@"There are: " stringByAppendingString:Named(running)] : @"None is running: skyroom run --detach <App.app> starts one");
  }
  if (err) {
    *err = why;
  }
  return nil;
}
@end
