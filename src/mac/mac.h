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
//   ticks.m      its animations while the display sleeps
//   ui.m         how large its screen is and whether it still draws, for a script
//   ax.m         its accessibility elements, for a script
//   picture.m    a picture of its windows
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
// The numbers of the windows that would be seen, front to back, and the rectangle around them on the screen, from its upper left corner. Any
// thread.
NSArray<NSNumber *> *SRMacWindowsInFront(CGRect *around);
void SRMacMoveHome(void);
void SRMacWritePreferences(void);   // returns once all changes so far are on disk
void SRMacTakeEntitlements(void);
NSDictionary *SRMacEntitlements(void);   // the app's, not those of the copy that runs
void SRMacSignOutOfICloud(void);
void SRMacFocus(void);
void SRMacTick(void);
void SRMacSilenceWebViews(void);
void SRMacLoadItself(void);
void SRMacRefuseWhatLeaves(void);
void SRMacServe(mach_port_t host);  // once the app has launched

@class JSValue;
NSArray<NSWindow *> *SRMacWindows(void);   // those in front, front to back
CGRect SRMacBounds(void);                  // the rectangle around them: where it begins is 0, 0 for a script
void SRMacPicture(mach_port_t reply);      // to a send-once right, which this uses up; any thread
void SRMacInstallUI(JSValue *ui);
void SRMacInstallAX(JSValue *ax);
void SRMacWake(void);                      // before the app has a window
