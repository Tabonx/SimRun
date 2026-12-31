// secitem.h — the fake keychain (docs/keychain.md) for the library that SkyRoom inserts into an app.
#pragma once
#import <Foundation/Foundation.h>

// From now on the SecItem functions keep their items in `file` (include/keychain.h). The entitlements name the app's access groups.
void SRKeychainOpen(NSString *file, NSDictionary *entitlements);
