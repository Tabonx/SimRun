// privacy — `simrun privacy`: the app's permissions, as the user would change them in Settings. The tcc module keeps
// them; services it doesn't answer for can't be changed.
#import <Foundation/Foundation.h>
#import "app.h"
#import "system/system.h"
#import "tcc/tcc.h"

void SRPrivacyStart(void) {
  NSDictionary<NSString *, NSString *> *services = @{   // named as simctl names them, where it knows them
    @"notifications": @SR_NOTIFICATIONS_SERVICE,
    @"microphone": @"kTCCServiceMicrophone",
    @"camera": @"kTCCServiceCamera",
  };
  NSDictionary<NSString *, NSNumber *> *decisions = @{ @"grant": @(SRTCCAllowed), @"revoke": @(SRTCCDenied), @"reset": @(SRTCCUndetermined) };
  SRSystemOn(@"privacy", ^(NSDictionary *args, SRSystemReply reply) {
    NSString *service = args[@"service"], *action = args[@"action"];
    if (service && ![service isEqual:@"all"] && !services[service]) {
      reply(nil, [NSString stringWithFormat:@"There is no service %@ (all, %@)", service, [[services.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]]);
      return;
    }
    if (action && !decisions[action]) {
      reply(nil, [NSString stringWithFormat:@"%@ isn't grant, revoke or reset", action]);
      return;
    }
    NSMutableDictionary *now = [NSMutableDictionary dictionary];
    for (NSString *name in services) {
      if (!service || [service isEqual:@"all"] || [service isEqual:name]) {
        const char *id = services[name].UTF8String;
        if (action) {
          SRTCCDecide(id, decisions[action].intValue);
        }
        now[name] = @[ @"denied", @"not asked", @"allowed" ][SRTCCCurrentRight(id)];
      }
    }
    reply(now, nil);
  });
}
