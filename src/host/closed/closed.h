// closed.h — folders that neither a macOS app in SkyRoom nor the server for it may read: they are another app's, or macOS would ask the
// user about it, with a dialog that takes their keyboard. `skyroom test` copies what an .xctestrun file there needs, with the command's own access.
#pragma once
#import <Foundation/Foundation.h>

NSString *SRRealPath(NSString *path);   // as the kernel sees it (/private/tmp, not /tmp), also that of a file yet to be made
NSArray<NSString *> *SRClosedFolders(void);
BOOL SRIsClosed(NSString *path);   // looks at no file but for its name
