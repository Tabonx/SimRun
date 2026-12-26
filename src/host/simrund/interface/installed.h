// installed.h — which SimRun.app this is, and what refers to it: the one that tools/publish has put in ~/.local/share/simrun,
// the login item and the simrun command.
#pragma once
#import <Foundation/Foundation.h>

NSString *SRRealPath(NSString *path);
NSString *SRPublishedApp(void);      // through the `current` link, or nil
NSString *SRLastingApp(void);        // this one, by a path that outlives the next version
BOOL SRIsCheckout(void);             // this one is a checkout's build
// Calls `block` when another version is published, if this one was. Keep what it returns.
dispatch_source_t SRWhenPublished(dispatch_block_t block);

// A LaunchAgent rather than an SMAppService, which keeps the path of the version that registered it.
@interface SRLoginItem : NSObject
@property (class) BOOL on;
+ (void)update;                      // makes one there is start this SimRun
@end
