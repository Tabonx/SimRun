#pragma once
#import "presentation.h"

@interface SRRunActions : NSObject
- (instancetype)initWithWatch:(SRWatch *)watch window:(NSWindow *)window;
- (void)quit:(NSArray<SRThing *> *)runs;
- (void)forceServer:(SRThings *)group;
- (void)review:(NSArray<SRThing *> *)runs;
- (void)quitUnused:(NSArray<SRThing *> *)runs;
@end
