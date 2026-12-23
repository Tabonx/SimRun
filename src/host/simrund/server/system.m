// system.m — `simrun openurl`, `background`, `push`…: what iOS does to an app (docs/system.md). The app's system module
// does it, asked by a script; what is here is what the app can't do itself: being launched for it.
#import "server.h"

static NSString *JSON(id object) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingFragmentsAllowed error:nil];
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

NSDictionary<NSString *, NSString *> *SRLaunchVariables(NSDictionary *run) {
  NSDictionary *launch = run[@"launch"];
  return [launch isKindOfClass:NSDictionary.class] && [NSJSONSerialization isValidJSONObject:launch] ? @{ @"SYSTEM_LAUNCH": JSON(launch) } : nil;
}

@implementation SRServer (System)
- (void)systemRequest:(NSDictionary *)d client:(SRClient *)client {
  NSString *name = SRString(d, @"name");
  NSDictionary *args = [d[@"args"] isKindOfClass:NSDictionary.class] ? d[@"args"] : @{};
  if (!name || ![NSJSONSerialization isValidJSONObject:args]) {
    [client finish:SRError(@"usage", @"Bad request")];
    return;
  }
  NSDictionary *err = nil;
  SRRequest *r = [self instanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile") error:&err];
  BOOL launches = [name isEqual:@"openurl"] || [name isEqual:@"notifications-tap"] || ([name isEqual:@"push"] && [args[@"tap"] isEqual:@YES]);
  if (!r && launches && [self endedInstanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile")]) {
    NSMutableDictionary *again = [d mutableCopy];
    again[@"launch"] = @{ @"name": name, @"args": args };
    [self relaunch:again client:client];
    return;
  }
  NSMutableDictionary *eval = [d mutableCopy];
  eval[@"source"] = [NSString stringWithFormat:@"system.perform(%@, %@)", JSON(name), JSON(args)];
  eval[@"json"] = @YES;
  [self evalRequest:eval client:client];
}
@end
