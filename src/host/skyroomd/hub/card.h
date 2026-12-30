#pragma once
#import "presentation.h"

@interface SRHubCard : NSCollectionViewItem
@property(readonly) SRThing *thing;
- (void)show:(SRThing *)thing among:(NSArray<SRThing *> *)runs select:(dispatch_block_t)selectRun open:(dispatch_block_t)open quit:(dispatch_block_t)quit;
@end

@interface SRHubHeaderView : NSView <NSCollectionViewElement>
@property(readonly) NSButton *disclosure, *action;
@property(readonly) NSTextField *label;
- (void)head:(BOOL)heading; // the title of what follows, not a line about it
@end
