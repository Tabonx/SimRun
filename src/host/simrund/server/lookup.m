// lookup.m — which run a command means (server.h).
#import "server.h"

@implementation SRServer (Lookup)
- (NSArray<SRRequest *> *)runningInstances {
  NSMutableArray *a = [NSMutableArray array];
  for (SRRequest *r in _active) {
    if (r.session.pid > 0) {
      [a addObject:r];
    }
  }
  return a;
}

// "Showcase (pid 12), Showcase (pid 14, profile dark)"
static NSString *Named(NSArray<SRRequest *> *apps) {
  NSMutableArray *names = [NSMutableArray array];
  for (SRRequest *r in apps) {
    [names addObject:[NSString stringWithFormat:r.profile ? @"%@ (pid %d, profile %@)" : @"%@ (pid %d)", r.title, r.pid, r.profile]];
  }
  return [names componentsJoinedByString:@", "];
}

// The running instance `spec` names: a pid, a launch ID, or an app (its name, bundle ID, executable name or path); among those in
// `profile` if one is given ("default" too). Several matching instances are an error.
- (SRRequest *)instanceMatching:(NSString *)spec profile:(NSString *)profile error:(NSDictionary **)err {
  SRRequest *r = [self instanceToLookAt:spec profile:profile error:err];
  [r askedFor];
  return r;
}
- (SRRequest *)instanceFor:(NSDictionary *)d client:(SRClient *)client error:(NSDictionary **)err {
  if (!client.isPerson) {
    return [self instanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile") error:err];
  }
  SRRequest *r = [self instanceToLookAt:SRString(d, @"instance") profile:nil error:err];
  [r.session used];
  return r;
}
- (SRRequest *)instanceToLookAt:(NSString *)spec profile:(NSString *)profile error:(NSDictionary **)err {
  return [self instanceToLookAt:spec profile:profile ended:NULL error:err];
}
- (SRRequest *)instanceToLookAt:(NSString *)spec profile:(NSString *)profile ended:(SRRequest **)ended error:(NSDictionary **)err {
  NSDictionary *why = nil;
  SRRequest *r = [self instanceMatching:spec profile:profile among:[self runningInstances] error:&why], *last = nil;
  if ([why[@"code"] isEqual:@"no_such_app"]) {
    for (SRRequest *old in _ended) {
      last = [self instanceMatching:spec profile:profile among:@[ old ] error:nil] ?: last;
    }
  }
  if (last) {
    NSMutableDictionary *d = [[self describeExit:last] mutableCopy];
    [d addEntriesFromDictionary:SRError(@"app_exited", @"%@ isn't running: it %@", last.title, d[@"exit"][@"reason"])];
    why = d;
  }
  if (ended) {
    *ended = last;
  }
  if (err) {
    *err = why;
  }
  return r;
}
- (SRRequest *)instanceMatching:(NSString *)spec profile:(NSString *)profile among:(NSArray<SRRequest *> *)instances error:(NSDictionary **)err {
  NSDictionary *__autoreleasing ignored;
  err = err ? err : &ignored;
  if (!spec) {
    *err = SRError(@"usage", @"Which app? Give a pid or an app (simrun list shows them)");
    return nil;
  }
  BOOL byPid = [spec rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
  NSString *want = [SREnvironment normalizedProfile:profile];
  NSMutableArray<SRRequest *> *found = [NSMutableArray array];
  for (SRRequest *r in instances) {
    if (profile && ![SREnvironment profile:r.profile isProfile:want]) {
      continue;
    }
    NSString *exe = r.argv.firstObject;
    BOOL match = byPid ? r.pid == spec.intValue
                       : [r.launchID isEqualToString:spec] || [r.title caseInsensitiveCompare:spec] == NSOrderedSame ||
                         (r.bundleID && [r.bundleID caseInsensitiveCompare:spec] == NSOrderedSame) ||
                         [exe.lastPathComponent isEqualToString:spec] || [exe isEqualToString:spec] || [r.appPath isEqualToString:spec.stringByStandardizingPath];
    if (match) {
      [found addObject:r];
    }
  }
  if (found.count == 1) {
    return found[0];
  }
  NSString *where = profile ? [NSString stringWithFormat:@" in profile %@", want ?: @"default"] : @"";
  if (!found.count) {
    *err = SRError(@"no_such_app", @"No running app matches \"%@\"%@. %@", spec, where,
                   instances.count ? [@"There are: " stringByAppendingString:Named(instances)] : @"None is running: simrun run --detach <App.app> starts one");
  } else {
    *err = SRError(@"ambiguous_app", @"%@ is running %lu times%@: %@. Give a pid%@", spec, (unsigned long)found.count, where,
                   Named(found), profile ? @"" : @" or --profile");
  }
  return nil;
}
@end
