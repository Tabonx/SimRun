// pasteboardhost.h — the Mac pasteboard as SRPB_SERVICE (include/pboard.h): what every app's pboard module (its fake
// pasted) reads and writes. Also tells the apps when a pasteboard changes behind their back, so UIKit drops its cache.
#pragma once
#import <Cocoa/Cocoa.h>
#include <mach/mach.h>

typedef NS_ENUM(NSInteger, SRPasteboards) {
  SRPasteboardsOwn,          // all its own, empty to begin with: parallel runs and the user's clipboard stay out of each other's way
  SRPasteboardsMacGeneral,   // the Mac's general one, the others its own
  SRPasteboardsShared,       // the Mac's general one and the one for Find, the others shared by all apps that have this
};

@interface SRPasteboardHost : NSObject
// Starts the sim2host listener. Returns a send right to its port (register it in simns as SRPB_SERVICE), or 0.
- (mach_port_t)start;
// What the app with this pid has for now. An app has pasteboards of its own until this says otherwise. An open connection keeps what it
// has after -forgetPid:, for the copies that are still on their way when the app ends.
- (void)setPid:(pid_t)pid has:(SRPasteboards)has;
- (void)forgetPid:(pid_t)pid;
@end
