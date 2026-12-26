// log.h — the inspector's Log tab: what the run's app has printed, as it goes on.
#pragma once
#import "inspector.h"

@interface SRLogView : SRInspectorTabView
// The file with it, or nil and why there is none to show.
- (void)show:(NSString *)path why:(NSString *)why;
@end
