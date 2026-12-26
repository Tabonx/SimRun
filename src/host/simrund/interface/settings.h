// settings.h — SimRun's settings (Settings…, ⌘,) and the sheet that asks for the first of them. The server reads them too.
#pragma once
#import <Cocoa/Cocoa.h>

extern NSString *const SRMenuBarKey, *const SRQuitUnusedKey, *const SRWelcomedKey;
BOOL SRIsOn(NSString *key);   // a setting that is on until it is switched off

@interface SRSettings : NSObject
@property (class, readonly) SRSettings *shared;
- (void)show;
+ (void)welcomeIn:(NSWindow *)window;
@end
