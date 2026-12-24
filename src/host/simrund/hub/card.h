// card.h — the hub's views: a card for an app or a simulator, and the line above a SimRun's.
#pragma once
#import <Cocoa/Cocoa.h>
#import "watch.h"

extern const CGFloat kSRCardMinWidth, kSRCardHeight, kSRHeaderHeight;

@interface SRHubCard : NSCollectionViewItem
- (void)show:(SRThing *)thing in:(SRThings *)group;
@property (readonly) SRThing *thing;
@property (readonly) NSButton *open, *stop;
@end

@interface SRHubHeader : NSView <NSCollectionViewElement>
- (void)show:(SRThings *)group;
@property (readonly) SRThings *group;
@property (readonly) NSButton *stop;
@end

NSString *SRPlaceOf(SRThings *server);   // which SimRun it is, for people
