// runs.m — the runs there are: listing them, bringing one to the front, quitting one (requests.m).
#import "server.h"

@implementation SRServer (Runs)
- (NSString *)systemOf:(SRRequest *)r {
  return r.mac ? [@"macOS " stringByAppendingString:SRMacVersion()] : [SRRuntime runtimeAtRoot:r.runtimeRoot].name ?: r.runtimeRoot ?: @"";
}

- (NSString *)misfitsOf:(SRRequest *)r {
  NSString *system = [self systemOf:r];
  NSMutableOrderedSet *parts = [NSMutableOrderedSet orderedSet];
  for (NSString *line in [SREnvironment misfitsIn:system]) {
    [parts addObject:[line componentsSeparatedByString:@":"][0]];
  }
  return parts.count ? [NSString stringWithFormat:@"some of %@, which SkyRoom can't fit into %@ (skyroom status)", [parts.array componentsJoinedByString:@", "], system] : nil;
}

- (NSArray<NSString *> *)lacksOf:(SRRequest *)r {
  NSString *misfits = [self misfitsOf:r];
  NSArray *lacks = [r.lacks ?: @[] arrayByAddingObjectsFromArray:misfits ? @[ misfits ] : @[]];
  return lacks.count ? lacks : nil;
}

- (NSDictionary *)describeInstance:(SRRequest *)r {
  NSMutableDictionary *m = [@{ @"pid": @(r.pid), @"title": r.title ?: @"", @"executable": r.argv.firstObject ?: @"",
                               @"runtime": [self systemOf:r],
                               @"platform": r.mac ? @"macOS" : @"iOS",
                               @"ready": @(r.session.isReady) } mutableCopy];
  if (r.appPath) {
    m[@"app"] = r.appPath;
  }
  if (r.bundleID) {
    m[@"bundleID"] = r.bundleID;
  }
  if (r.profile) {
    m[@"profile"] = r.profile;
  }
  m[@"launchID"] = r.launchID;
  m[@"cwd"] = SRString(r.request, @"cwd");
  m[@"attached"] = @(r.client != nil);
  m[@"owner"] = r.owner ?: SR_OWN;
  m[@"by"] = r.byPerson ? @"person" : @"agent";
  m[@"watched"] = @(r.session.watched);
  m[@"started"] = r.started;
  m[@"lastUsed"] = r.session.runsScript || r.inspectors ? [NSDate date] : r.lastUsed;
  m[@"device"] = r.mac ? @"Mac" : r.device.name;
  if (!r.session.windowOpen && (r.session.isReady || r.headless)) {
    m[@"headless"] = @YES;
  }
  if (r.session.suspended) {
    m[@"suspended"] = @YES;
  }
  m[@"log"] = r.logPath;
  m[@"lacks"] = [self lacksOf:r];
  return m;
}

- (void)listRequest:(NSDictionary *)d client:(SRClient *)client {
  NSMutableArray *list = [NSMutableArray array];
  for (SRRequest *r in _runs.running) {
    [list addObject:[self describeInstance:r]];
  }
  char runs[1024];
  skyroomd_runs_dir(runs, sizeof runs);
  [client finish:@{ @"instances": list, @"runs": @(runs), @"protocol": @SKYROOMD_PROTOCOL }];
}

- (void)frontRequest:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *none = nil;
  SRRequest *r = [self instanceToLookAt:SRString(d, @"instance") profile:SRString(d, @"profile") error:&none];
  if (r && !r.session.canOpenWindow) {
    [client finish:SRError(@"failed", @"%@ hasn't shown anything yet", r.title)];
    return;
  }
  SRSession *left = r ? nil : [self runWithID:d[@"instance"]].endedSession;   // the window of one that crashed
  [r.session ?: left openWindow:SRIsPerson(SRString(d, @"owner")) ? SROpeningFront : SROpeningBehind];
  [self appsChanged];
  [client finish:r || left.windowOpen ? @{ @"ok": @YES } : none];
}

- (void)quitRequest:(NSDictionary *)d client:(SRClient *)client {   // answers once the app has exited
  NSNumber *unused = d[@"ifUnused"];
  if (unused && !(unused.doubleValue > 0 && isfinite(unused.doubleValue))) {
    [client finish:SRError(@"usage", @"ifUnused must be a positive number of seconds.")];
    return;
  }
  NSDictionary *err = nil;
  SRRequest *r = unused ? [self instanceToLookAt:SRString(d, @"instance") profile:nil error:&err] : [self instanceFor:d client:client error:&err];
  if (!r) {
    [client finish:err];
    return;
  }
  if (unused && (![d[@"instance"] isEqual:r.launchID] || r.client || r.session.watched || r.session.runsScript || r.inspectors ||
                 -r.lastUsed.timeIntervalSinceNow < unused.doubleValue)) {
    [client finish:SRError(@"in_use", @"This run is in use again.")];
    return;
  }
  SRSession *session = r.session;
  NSString *title = r.title;
  [r afterExit:^{
    NSString *warning = session.leftBecause ? [NSString stringWithFormat:@"%@ was quit, but its process %d is still there: %@", title, session.pid, session.leftBecause]
                        : session.hung      ? [title stringByAppendingString:@" hangs: its main thread didn't answer, so it was killed"]
                                            : nil;
    [client finish:warning ? @{ @"ok": @YES, @"warning": warning } : @{ @"ok": @YES }];
  }];
  if ([d[@"untold"] isEqual:@YES]) {
    [r.session terminateUntold];
  } else {
    [r.session terminate];
  }
}
@end
