#pragma once
#import "watch.h"

@interface SRHub : NSObject
+ (instancetype)shared;
- (instancetype)initWithWatch:(SRWatch *)watch;
- (void)showInFront:(BOOL)front;
- (void)reviewUnused;
@property(readonly) SRWatch *watch;
@property(readonly) NSWindow *window;
@end
