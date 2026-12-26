#pragma once
#import "apps/builds.h"
#import "presentation.h"

NSString *SRAppPageKey(SRApp *app); // its page, as `selection` says it

@interface SRRunSidebar : NSViewController
@property(copy) dispatch_block_t onSelect;
@property(readonly) NSString *selection;
- (void)select:(NSString *)page;
- (void)show:(NSArray<SRThing *> *)runs names:(NSDictionary<NSString *, NSString *> *)names apps:(NSArray<SRApp *> *)apps unused:(NSUInteger)unused ended:(NSUInteger)ended;
@end
