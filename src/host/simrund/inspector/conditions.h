// conditions.h — the inspector's Conditions tab: what the run's app runs under, how that differs from the default, and what iOS can do to it.
#pragma once
#import <Cocoa/Cocoa.h>

@interface SRConditionsView : NSView
// A person wants a change (conditionrows.h), or { do: takeover, relaunch, copy or reset }.
@property (copy) void (^onChange)(NSDictionary *change);
// `why`: nothing can be changed, and why; nil: it can. `looking`: because the run is an agent's, and can be taken over.
- (void)show:(NSDictionary *)conditions languages:(NSArray<NSString *> *)languages why:(NSString *)why looking:(BOOL)looking;
@end
