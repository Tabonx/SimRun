#pragma once
#import "watch.h"

@interface SRHistory : NSObject
@property(readonly) NSArray<SRThing *> *ended;
@property(readonly) NSSet<NSString *> *folders; // with the records of every SimRun there has been
@property(copy) dispatch_block_t onChange;
- (void)update:(NSArray<SRThings *> *)groups;
@end
