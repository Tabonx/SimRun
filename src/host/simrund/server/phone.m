// phone.m — what the page on a phone does with the runs, by the rules of their windows (server.h, remote/remote.h).
#import "server.h"

@implementation SRServer (Phone)
- (SRRequest *)run:(NSString *)launchID among:(NSArray<SRRequest *> *)runs {
  for (SRRequest *r in runs) {
    if ([r.launchID isEqualToString:launchID]) {
      return r;
    }
  }
  return nil;
}
- (SRSession *)sessionOf:(NSString *)launchID {
  return [self run:launchID among:[self runningInstances]].session;
}
- (NSString *)endOf:(NSString *)launchID {
  SRRequest *r = [self run:launchID among:_ended];
  return r ? [NSString stringWithFormat:@"%@ %@.", r.title, [self describeExit:r][@"exit"][@"reason"]] : @"That run has ended.";
}
- (NSString *)costOfEnding:(NSString *)launchID {
  return [self whatEndingTakes:[self run:launchID among:_active]];
}
- (BOOL)canRelaunch:(NSString *)launchID {
  return [self run:launchID among:[_active arrayByAddingObjectsFromArray:_ended]] != nil;
}
- (void)relaunch:(NSString *)launchID then:(void (^)(NSString *, NSString *))done {
  SRRequest *r = [self run:launchID among:[_active arrayByAddingObjectsFromArray:_ended]];
  [self start:[self requestAgain:r] replacing:r opening:SROpeningNone then:^(SRRequest *again, NSString *problem) {
    done(again.launchID, problem);
  }];
}
- (void)switchAppearanceOf:(NSString *)launchID {
  SRRequest *r = [self run:launchID among:_active];
  r.lastUsed = [NSDate date];
  [r.session runScript:@"await app.set({ appearance: app.settings().appearance === 'dark' ? 'light' : 'dark' })" flags:0 output:^(NSString *key, NSString *text) {}];
}
@end
