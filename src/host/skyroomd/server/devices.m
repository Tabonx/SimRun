// devices.m — the runtimes and device types an app can run as (requests.m).
#import "server.h"
#import "closed/closed.h"

@implementation SRServer (Devices)
- (void)runtimesRequest:(NSDictionary *)d client:(SRClient *)client {
  SRRuntime *current = [SRRuntime runtimeAtRoot:SREnvironment.runtimeRoot];
  NSMutableArray *list = [NSMutableArray array];
  BOOL listed = NO;
  for (SRRuntime *rt in SREnvironment.installedRuntimes) {
    BOOL cur = [rt.build isEqualToString:current.build];
    listed |= cur;
    [list addObject:@{ @"name": rt.name, @"version": rt.version, @"build": rt.build, @"root": rt.root, @"current": @(cur) }];
  }
  if (current && !listed) {   // SKYROOM_RUNTIME_ROOT outside the installed ones
    [list addObject:@{ @"name": current.name, @"version": current.version, @"build": current.build, @"root": current.root, @"current": @YES }];
  }
  [client finish:@{ @"runtimes": list }];
}

- (void)devicesRequest:(NSDictionary *)d client:(SRClient *)client {
  NSString *spec = SRString(d, @"runtime"), *closed = SRProblemWithPaths(@[ spec ?: @"" ]);
  if (closed) {
    [client finish:SRError(@"failed", @"%@", closed)];
    return;
  }
  SRRuntime *rt = spec ? [SREnvironment runtimeMatching:spec] : [SREnvironment defaultRuntime];
  if (!rt) {
    [client finish:SRError(@"failed", @"%@", SRNoRuntime(spec))];
    return;
  }
  SRDeviceType *def = [SREnvironment defaultDeviceTypeForRuntime:rt];
  NSMutableArray *list = [NSMutableArray array];
  for (SRDeviceType *t in [SREnvironment deviceTypesForRuntime:rt]) {
    [list addObject:@{ @"identifier": t.identifier, @"name": t.name, @"width": @(t.screenWidth), @"height": @(t.screenHeight),
                       @"scale": @(t.screenScale), @"default": @([t.identifier isEqualToString:def.identifier]) }];
  }
  [client finish:@{ @"runtime": rt.name, @"devices": list }];
}
@end
