// none.m — in place of the rest of remote/ in a build without remote control (make REMOTE=0).
#import "remote.h"

@implementation SRRemoteControl
- (instancetype)initWithSessions:(NSArray<SRSession *> *(^)(void))sessions {
  return nil;
}
- (BOOL)setEnabled:(BOOL)on error:(NSString **)error {
  return NO;
}
- (void)startIfEnabled {
}
- (void)resetAccessKey {
}
@end
