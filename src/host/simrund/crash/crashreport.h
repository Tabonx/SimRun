// crashreport.h — why an app died: macOS's crash report on it, made readable, with the last lines it printed. Kept in
// crashes/ next to SimRun's log, where `simrun crash` finds it (docs/crashes.md).
#pragma once
#import <Foundation/Foundation.h>

@interface SRCrash : NSObject
@property (copy) NSString *title, *bundleID, *executable;
@property (copy) NSString *output;   // what it printed, if SimRun has that (nil: it went to a client's terminal)
@property pid_t pid;
@property int status;                // wait(2)'s

// Whether an app that ended with `status` crashed; `asked`: SimRun told it to quit.
+ (BOOL)isCrash:(int)status asked:(BOOL)asked;
// Looks for the crash report, which macOS writes a moment after the app has ended; then calls `done` with the text on the
// main thread.
- (void)explain:(void (^)(NSString *text))done;
@end
