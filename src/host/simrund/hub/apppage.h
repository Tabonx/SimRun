// apppage.h — what the page of an app (hub.h) has besides its runs: its builds, its data and its Watch app.
#pragma once
#import "apps/builds.h"

// A line of it: what it is, two things about it, and what can be done with it.
@interface SRPageRow : NSObject
@property(copy) NSString *identifier, *title, *detail, *more, *button; // `button` nil: a menu alone
@property(copy) dispatch_block_t press;
@property(copy) NSMenu * (^menu)(void);
@end
@interface SRPageLine : NSCollectionViewItem
- (void)show:(SRPageRow *)row;
@end

// nil if `reply` says that what `request` names is deleted. A server from before an update answers a running profile without `error`.
NSString *SRWhyNotDeleted(NSDictionary *request, NSDictionary *reply);

@interface SRAppPage : NSObject
- (instancetype)initWithWindow:(NSWindow *)window;
@property(copy) dispatch_block_t onChange;
- (void)show:(SRApp *)app;  // from now on, or as it is now
@property(readonly) NSString *sentence; // what Run does
@property(readonly) NSArray<NSString *> *sections;
@property(readonly) NSDictionary<NSString *, NSArray<SRPageRow *> *> *rows;
@end
