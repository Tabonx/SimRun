#pragma once
#import "watch.h"

@interface SRHistory : NSObject
@property(readonly) NSArray<SRThing *> *ended;
@property(copy) dispatch_block_t onChange;
- (void)update:(NSArray<SRThings *> *)groups;
@end
