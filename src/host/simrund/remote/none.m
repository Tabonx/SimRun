// none.m — in place of the rest of remote/ in a build without remote control (make REMOTE=0).
#import "remote.h"

NSString *const SRRemoteEnabledKey = @"SRRemoteControlEnabled";

@implementation SRRemoteControl
- (instancetype)initWithHost:(id<SRRemoteHost>)host {
  return nil;
}
- (BOOL)setEnabled:(BOOL)on error:(NSString **)error {
  return NO;
}
- (void)startIfEnabled {
}
- (void)runsChanged {
}
- (void)resetAccessKey {
}
@end
