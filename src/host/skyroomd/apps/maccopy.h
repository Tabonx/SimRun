// maccopy.h — what a run of a macOS app has on disk beside its data: a copy of the app, for macOS inserts libraries only into one that
// isn't signed to refuse them, and the list of its pasteboards (src/mac/pasteboard.m). In the user's temporary folder, not in their
// home: LaunchServices would take a copy there for the app that opens its links and documents.
#pragma once
#import <Foundation/Foundation.h>

// Copies `app` for a run called `name`. Returns the folder of the run, with the copy in it under the app's own name, or nil and why
// not. `lacks`: what the app has and the copy doesn't, for who runs it.
NSString *SRMacCopy(NSString *app, NSString *name, NSArray<NSString *> **lacks, NSString **error);
void SRDeleteMacRun(NSString *folder);        // also its pasteboards. Its app has ended
void SRDeleteMacRunsLeftBehind(void);         // by servers that have ended without
