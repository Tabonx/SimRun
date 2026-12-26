// data.h — the inspector's Data tab: the profile of the run, its saved states and its keychain items.
#pragma once
#import "inspector.h"

@interface SRDataView : SRInspectorTabView
// A person wants to { do: save | reset }, { do: restore | delete, state: name } or { do: forget, item: a keychain item }.
@property (copy) void (^onChange)(NSDictionary *change);
- (void)show:(NSString *)identifier name:(NSString *)name profile:(NSString *)profile enabled:(BOOL)enabled;
- (void)refresh;   // something has changed there
@end

// { kind, name, value: a password's text or nil, size: of other data }
NSDictionary *SRDescribeKeychainItem(NSDictionary *item);
