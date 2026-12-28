// shared.h — what the server needs of the interface too.
#pragma once
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN
extern NSString *const SRMenuBarKey, *const SRQuitUnusedKey, *const SRWelcomedKey; // settings
BOOL SRIsOn(NSString *key);                                                        // a setting that is on until it is switched off
// Shows the interface, started if need be. `args` as in interface.h.
void SROpenInterface(NSArray<NSString *> *args);
void SROpenApp(NSString *app, NSArray<NSString *> *args, void (^done)(BOOL opened));
// An alert that doesn't hold up a quit or a logout, as AppKit's do.
NSAlert *SRAlert(NSString *title, NSString *text);
// Its first button, `verb`, deletes something. Return takes the second instead: `instead`, or Cancel if that is nil.
NSAlert *SRDeletingAlert(NSString *title, NSString *text, NSString *verb, NSString *_Nullable instead);
NS_ASSUME_NONNULL_END
