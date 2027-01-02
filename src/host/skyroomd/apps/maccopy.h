// maccopy.h — what a run of a macOS app has on disk beside its data: a copy of the app, for macOS inserts libraries only into one that
// isn't signed to refuse them. In the user's temporary folder, not in their home: LaunchServices would take a copy
// there for the app that opens its links and documents. The folders have numbers that are used again: macOS never forgets a path an app
// has started from, and looks through all of those with the app's name whenever it starts.
#pragma once
#import <Foundation/Foundation.h>

// The folder of a run. While the server or a process of the app has `lock` open, no other run gets the folder.
@interface SRMacRun : NSObject
@property (readonly) NSString *folder;
@property (readonly) int lock;
- (void)end;      // its app has ended: the copy stays for the next run, for macOS takes its time to check a new one
- (void)delete;
+ (void)deleteEnded;
+ (void)deleteThoseLeftBehind;   // by servers that have ended without
@end

// Copies `app` for a run, which gets the copy under the app's own name, or returns nil and why not. `lacks`: what the app has and the
// copy doesn't, for who runs it.
SRMacRun *SRMacCopy(NSString *app, NSArray<NSString *> **lacks, NSString **error);
