// apppage.h — what the page of an app (hub.swift) has besides its runs: its builds and its data.
#pragma once
#import "apps/builds.h"

NS_ASSUME_NONNULL_BEGIN
// A line of it: what it is, two things about it, and what can be done with it.
@interface SRPageRow : NSObject
@property(copy) NSString *identifier;
@property(copy, nullable) NSString *title, *detail, *more, *button; // `button` nil: a menu alone
@property(copy, nullable) dispatch_block_t press;
@property(copy, nullable) NSMenu * (^menu)(void);
@end
@interface SRPageLine : NSCollectionViewItem
- (void)show:(SRPageRow *)row;
@end

@interface SRAppPage : NSObject
- (instancetype)initWithWindow:(NSWindow *)window;
@property(copy, nullable) dispatch_block_t onChange;
- (void)show:(nullable SRApp *)app;               // from now on, or as it is now
@property(readonly, nullable) NSString *sentence; // what Run does
@property(readonly, nullable) NSArray<NSString *> *sections;
@property(readonly, nullable) NSDictionary<NSString *, NSArray<SRPageRow *> *> *rows;
@end
NS_ASSUME_NONNULL_END
