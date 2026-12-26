#pragma once
#import "presentation.h"

@interface SRRunSidebar : NSViewController
@property(copy) dispatch_block_t onSelect;
@property(readonly) NSString *selection;
- (void)select:(NSString *)page;
- (void)show:(NSArray<SRThing *> *)runs names:(NSDictionary<NSString *, NSString *> *)names unused:(NSUInteger)unused ended:(NSUInteger)ended;
@end
