#pragma once
#import "watch.h"

NS_ASSUME_NONNULL_BEGIN
@interface SRThing (Presentation)
@property(readonly) NSString *name, *checkout, *checkoutKey, *profile, *device, *ownerText, *details;
@property(readonly, nullable) NSString *appIdentifier; // as its data goes by, nil: a bare binary's
- (NSString *)statusWithSymbol:(NSString *_Nullable *_Nonnull)symbol tint:(NSColor *_Nonnull *_Nonnull)tint;
@property(readonly) NSString *quitTitle;
- (BOOL)matches:(NSString *)search;
- (NSString *)placeAmong:(NSArray<SRThing *> *)runs; // its checkout, and what tells it from the others there
- (NSString *)subtitleAmong:(NSArray<SRThing *> *)runs;
@end

NSString *SRCount(NSUInteger count, NSString *noun);
NSString *SRTotal(NSArray<SRThing *> *runs);
BOOL SRCanQuit(NSArray<SRThing *> *runs);
NSString *SRQuitLabel(NSArray<SRThing *> *runs);
NSString *SRQuitTitle(NSArray<SRThing *> *runs);
NSArray<SRThing *> *SRSortedRuns(NSArray<SRThing *> *runs);
NSDictionary<NSString *, NSString *> *SRCheckoutNames(NSSet<NSString *> *keys);
// Gives each its checkoutFolder. `also`: the key of a checkout without runs, or nil.
NSDictionary<NSString *, NSString *> *SRNameCheckouts(NSArray<SRThing *> *runs, NSString *_Nullable also);
NS_ASSUME_NONNULL_END
