// overview.h — what the page shows of the runs and does with them: the overview (hub/) in a browser. It watches this server as the overview does, so
// what counts as unused, what is asked before a quit and which crashes are news (interface/crashes.h) are the same.
#pragma once
#import "peer.h"

@interface SRRemoteOverview : NSObject
- (instancetype)initWithHost:(id<SRRemoteHost>)host;
- (void)add:(SRRemotePeer *)page;   // it gets everything there is, then what changes
- (void)remove:(SRRemotePeer *)page;
- (void)handle:(NSDictionary *)message from:(SRRemotePeer *)page;
@end
