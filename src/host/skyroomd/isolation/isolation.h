// isolation.h — keeps an app out of the Mac's files (`skyroom run --sandbox`, SANDBOX=1), as a phone would: docs/reference.md.
#pragma once
#import <Foundation/Foundation.h>

@interface SRIsolation : NSObject
+ (BOOL)wantedBy:(NSArray<NSString *> *)env;
// `argv` and `env` changed so that the app starts confined to `home`, its data container, what apps share in the
// simulated device's data directory `shared`, and `files`, which it may also change.
+ (NSArray<NSString *> *)isolate:(NSArray<NSString *> *)argv home:(NSString *)home shared:(NSString *)shared
                           files:(NSArray<NSString *> *)files env:(NSMutableArray<NSString *> *)env;
// The same for a macOS app: always confined, mostly by what is left out, to `home` (docs/macos.md). macOS lets it reach the window
// server and the pasteboards only with a pass in SKYROOM_PASS, which mac.dylib takes once it hides the app.
+ (NSArray<NSString *> *)isolateMacApp:(NSArray<NSString *> *)argv home:(NSString *)home env:(NSMutableArray<NSString *> *)env;
// Lets a confined app use `path`, which the user chose in a file picker: a token it exchanges for access.
+ (NSString *)tokenForPath:(NSString *)path;
// The same for a macOS app: a token for each, then those for the folders of the files, without which AppKit saves no document. "" for a closed
// folder and one that holds it, such as the user's home (closed.h).
+ (NSArray<NSString *> *)tokensForMacAppToUse:(NSArray<NSString *> *)paths;
@end
