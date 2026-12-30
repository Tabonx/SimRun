#pragma once
#import "presentation.h"

NS_ASSUME_NONNULL_BEGIN
@interface SRRunActions : NSObject
- (instancetype)initWithWatch:(SRWatch *)watch window:(NSWindow *)window;
- (void)quit:(NSArray<SRThing *> *)runs;
- (void)forceServer:(SRThings *)group;
- (void)review:(NSArray<SRThing *> *)runs;
- (void)quitUnused:(NSArray<SRThing *> *)runs;
@end
NS_ASSUME_NONNULL_END
