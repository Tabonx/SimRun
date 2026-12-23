// hub.h — the Hub window: everything running.h finds on this Mac, live, with buttons to open and quit it (docs/hub.md).
#pragma once
#import <Cocoa/Cocoa.h>

@interface SRHub : NSObject
+ (instancetype)shared;
- (void)show;
@end
