// mac.h — what the parts of mac.dylib share. SkyRoom inserts it into a macOS app: the app has windows nobody sees, the data of its
// profile and pasteboards of its own (docs/macos.md).
//
//   mac.m        the order in which that is set up, before any code of the app runs
//   hide.m       its windows, the menu bar and the Dock
//   status.m     its items in the menu bar
//   panels.m     its panels that open and save files
//   leave.m      what it may not do to the displays, the keyboard, other apps, fonts and downloads
//   web.m        the sound and the microphone of its web views
//   home.m       its home, preferences and app groups
//   pasteboard.m its pasteboards
//   notify.m     its Darwin notifications
//   entitlements.m the entitlements that it has where it came from
//   icloud.m     iCloud, signed out
//   focus.m      which of its windows is key
//   ticks.m      its animations while the display sleeps
//   settings.m   its appearance
//   bundle.m     what LaunchServices says about it
//   ui.m         how large its screen is and whether it still draws, for a script
//   input.m      the mouse and the keyboard of a script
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
void SRMacTakeStatusItems(void);
NSArray<NSWindow *> *SRMacStatusItems(void);   // the windows of those that would be seen, each where it is in the menu bar
BOOL SRMacIsStatusItem(NSWindow *window);
BOOL SRMacToggleStatusItem(NSWindow *window);  // opens or closes the window that Control Center would; NO: a click does it
void SRMacMoveHome(void);
void SRMacWritePreferences(void);   // returns once all changes so far are on disk
void SRMacTakeEntitlements(void);
NSDictionary *SRMacEntitlements(void);   // the app's, not those of the copy that runs
void SRMacSignOutOfICloud(void);
void SRMacFocus(void);
void SRMacTick(void);
void SRMacStartSettings(void);
void SRMacKnowItself(void);
void SRMacSilenceWebViews(void);
void SRMacLoadItself(void);
void SRMacRefuseWhatLeaves(void);
void SRMacTakePanels(void);
NSArray<NSString *> *SRMacOpenedURLs(void);
void SRMacServe(mach_port_t host);  // once the app has launched
void SRMacSend(int message, mach_port_t reply, NSDictionary *what);   // to SkyRoom, as an sr_script_msg_t; reply: a receive right, or 0

@class JSValue;
NSArray<NSWindow *> *SRMacWindows(void);   // those in front, front to back
CGRect SRMacBounds(void);                  // the rectangle around them: where it begins is 0, 0 for a script
void SRMacPicture(mach_port_t reply);      // to a send-once right, which this uses up; any thread
void SRMacInstallUI(JSValue *ui);
void SRMacInstallInput(JSValue *ui);
void SRMacInstallSettings(JSValue *settings);
void SRMacTakeInput(void);
void SRMacNothingCame(NSString *why);      // of the last input
void SRMacTakeShortcuts(void);
void SRMacReleaseInput(void);
void SRMacPressReturn(void);
NSMenu *SRMacOpenMenu(void);
NSMenuItem *SRMacItemWith(NSString *shortcut, NSMenu *menu, BOOL enabled);
NSString *SRMacShortcut(NSString *character, NSEventModifierFlags flags);
// What a click at a point of a script's gets to.
NSWindow *SRMacWindowAt(CGPoint p);
void SRMacAimAt(NSWindow *window, CGPoint p);   // the next one gets to this window, as if it were in front
NSView *SRMacViewAt(NSWindow *window, CGPoint p);
BOOL SRMacRaise(NSWindow *window);         // to the front and key, as a click on it does; NO if it is
BOOL SRMacIsKey(NSWindow *window);         // or what belongs to it is
NSPoint SRMacOnScreen(CGPoint p);
BOOL SRMacIsChoosing(void);                // an item of a menu, which hasn't done yet what it does
void SRMacInstallAX(JSValue *ax);
void SRMacWake(void);                      // before the app has a window
