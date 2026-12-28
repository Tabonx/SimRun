// clitool.h — the simrun command: links /usr/local/bin/simrun to the simrun in SimRun.app (Contents/Helpers/simrun), so a
// terminal or a coding agent finds `simrun` on its PATH.
#pragma once
#import <Foundation/Foundation.h>

@interface SRCommandLineTool : NSObject
@property (class, readonly) BOOL installed;    // of some SimRun.app
@property (class, readonly) BOOL canInstall;   // it is no SimRun Dev, has its simrun, and no install is underway
// Asks before replacing whatever is at /usr/local/bin/simrun, links it, and says why if that fails. When the user can't
// write /usr/local/bin, macOS asks for an administrator's name and password in its own dialog.
+ (void)installThen:(dispatch_block_t)done;
@end
