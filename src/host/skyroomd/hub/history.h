#pragma once
#import "watch.h"

NS_ASSUME_NONNULL_BEGIN
@interface SRHistory : NSObject
@property(readonly, nullable) NSArray<SRThing *> *ended;
@property(readonly) NSSet<NSString *> *folders; // with the records of every SkyRoom there has been
@property(copy, nullable) dispatch_block_t onChange;
- (void)update:(NSArray<SRThings *> *)groups;
@end
NS_ASSUME_NONNULL_END
