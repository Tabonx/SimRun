#pragma once
#import "presentation.h"

@interface SRRunDetails : NSViewController
@property BOOL showsServer;
@property(copy) void (^open)(SRThing *thing);
@property(copy) void (^quit)(NSArray<SRThing *> *runs);
- (void)show:(NSArray<SRThing *> *)runs;
@end
