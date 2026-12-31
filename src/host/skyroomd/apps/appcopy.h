// appcopy.h — a changed copy of an app, signed so that macOS runs it (devicebuild.h, maccopy.h).
#pragma once
#import <Foundation/Foundation.h>

// Clones the bundle `app` to `copy`, so only the files changed take space, and signs all code in it ad hoc: without entitlements and
// hardened runtime. `leavesOut` is asked about each folder, a path in the bundle; `change` gets the path of each file, but not of
// signatures and provisioning profiles, which go. Returns why it can't, as `change` does, or nil.
NSString *SRCopyApp(NSString *app, NSString *copy, BOOL (^leavesOut)(NSString *folder), NSString *(^change)(NSString *path, BOOL machO));

NSString *SRInfoPlistOf(NSString *bundle);     // Info.plist, or Contents/Info.plist of a macOS bundle
NSString *SRExecutableOf(NSString *bundle);    // or nil
