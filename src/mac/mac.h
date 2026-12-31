// mac.h — what the parts of mac.dylib share. SkyRoom inserts it into a macOS app: the app has windows nobody sees, the data of its
// profile and pasteboards of its own (docs/macos.md).
//
//   mac.m        the order in which that is set up, before any code of the app runs
//   hide.m       its windows, the menu bar and the Dock
//   leave.m      what it may not do to the displays, the keyboard, other apps, fonts and downloads
//   web.m        the sound and the microphone of its web views
//   home.m       its home, preferences and app groups
//   pasteboard.m its pasteboards
//   entitlements.m the entitlements that it has where it came from
//   icloud.m     iCloud, signed out
//   focus.m      which of its windows is key
//   platform.m   the platform of the script engine (script/platform.h), and quitting
//
// Env: SKYROOM_RUN (the folder of this run), SKYROOM_PASS (what the sandbox profile wants for the window server and the
// pasteboards), CFFIXED_USER_HOME.
#pragma once
#import <AppKit/AppKit.h>
#include <mach/mach.h>

#define SR_INTERPOSE(new, old) \
  __attribute__((used, section("__DATA,__interpose"))) static struct { \
    const void *n, *o; \
  } interpose_##old = { (const void *)new, (const void *)old };

// Has a function do nothing. It says that it worked, or gives NULL.
#define SR_LEAVE_OUT(function) \
  extern int function(void); \
  SR_INTERPOSE(SRNothing, function)
long SRNothing(void);

// Ends the app: `why` is its last word, for who ran it (protocol.h, SR_LAST_WORDS).
void SRMacEnd(NSString *why) __attribute__((noreturn));

void SRMacHide(void);
void SRMacMoveHome(void);
void SRMacWritePreferences(void);   // returns once all changes so far are on disk
void SRMacTakeEntitlements(void);
NSDictionary *SRMacEntitlements(void);   // the app's, not those of the copy that runs
void SRMacSignOutOfICloud(void);
void SRMacFocus(void);
void SRMacSilenceWebViews(void);
void SRMacLoadItself(void);
void SRMacServe(mach_port_t host);  // once the app has launched
