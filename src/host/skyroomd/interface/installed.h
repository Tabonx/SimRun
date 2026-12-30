// installed.h — which SkyRoom.app this is, and what refers to it: the one that tools/publish has put in ~/.local/share/skyroom,
// the login item and the skyroom command.
#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
NSString *SRRealPath(NSString *path);
NSString *_Nullable SRPublishedApp(void); // through the `current` link, or nil
NSString *SRLastingApp(void);        // this one, by a path that outlives the next version
// Calls `block` when another version is published, if this one was. Keep what it returns.
dispatch_source_t _Nullable SRWhenPublished(dispatch_block_t block);

// A LaunchAgent rather than an SMAppService, which keeps the path of the version that registered it.
@interface SRLoginItem : NSObject
@property (class) BOOL on;
+ (void)update;                      // makes one there is start this SkyRoom, unless it is only a build for tools/publish
@end
NS_ASSUME_NONNULL_END
