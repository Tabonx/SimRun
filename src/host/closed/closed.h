// closed.h — folders that neither a macOS app in SkyRoom nor the server for it may read: they are another app's, or macOS would ask the
// user about it, with a dialog that takes their keyboard. `skyroom test` copies what an .xctestrun file there needs, with the command's own access.
#pragma once
#import <Foundation/Foundation.h>

NSString *SRRealPath(NSString *path);   // as the kernel sees it (/private/tmp, not /tmp), also that of a file yet to be made
NSArray<NSString *> *SRClosedFolders(void);
BOOL SRIsClosed(NSString *path);   // looks at no file but for its name
BOOL SRHoldsClosed(NSString *path);   // one is somewhere in it
// Whether macOS would ask the user, or has been told no, if this process read or wrote `path`. It asks nobody itself.
BOOL SRNeedsConsent(NSString *path);
// Why SkyRoom leaves alone what a client named by one of these paths, or nil: macOS would ask the user in a dialog that takes the keyboard.
NSString *SRProblemWithPaths(NSArray<NSString *> *paths);
