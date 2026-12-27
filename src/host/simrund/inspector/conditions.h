// conditions.h — the inspector's Conditions tab: what the run's app runs under, how that differs from the default, and what iOS can do to it.
#pragma once
#import "inspector.h"

@interface SRConditionsView : SRInspectorTabView
// A person wants a change (conditionrows.h), or { do: relaunch, copy or reset }.
@property (copy) void (^onChange)(NSDictionary *change);
- (void)show:(NSDictionary *)conditions languages:(NSArray<NSString *> *)languages enabled:(BOOL)enabled;
@end
