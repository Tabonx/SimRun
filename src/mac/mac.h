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
//   ticks.m      what moves in it while the displays sleep
//   settings.m   its appearance
//   bundle.m     what LaunchServices says about it
//   ui.m         how large its screen is and whether it still draws, for a script
//   input.m      the mouse and the keyboard of a script
//   drag.m       drag and drop inside the app
//   ax.m         its accessibility elements, for a script
//   axweb.m      what is on its web pages, for a script
//   menus.m      its menus and their shortcuts, for a script
//   shortcuts.m  the shortcuts it has for the whole Mac
//   picture.m    pictures of its windows
//   inspect.m    its layers
//   platform.m   the platform of the script engine (script/platform.h), and quitting
//
// Env: SKYROOM_RUN (the folder of this run), SKYROOM_APP (the app that runs there as a copy), SKYROOM_PASS (what the sandbox profile
// wants for the window server), SKYROOM_SETTINGS (settings.m), CFFIXED_USER_HOME.
#pragma once
#import <AppKit/AppKit.h>
#include <mach/mach.h>
#import <objc/runtime.h>
#include "sim/common/hook.h"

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
// The numbers of the windows that would be seen, front to back, the rectangle around them on the screen, from its upper left corner, and that
// around those that reach onto a display. Any thread.
NSArray<NSNumber *> *SRMacWindowsInFront(CGRect *around, CGRect *shown);
void SRMacTakeStatusItems(void);
NSArray<NSWindow *> *SRMacStatusItems(void);   // the windows of those that would be seen, each where it is in the menu bar
BOOL SRMacIsStatusItem(NSWindow *window);
BOOL SRMacToggleStatusItem(NSWindow *window);  // opens or closes the window that Control Center would; NO: a click does it
void SRMacMoveHome(void);
void SRMacWritePreferences(void);   // returns once all changes so far are on disk
void SRMacTakeEntitlements(void);
NSDictionary *SRMacEntitlements(void);   // the app's, not those of the copy that runs
void SRMacSignOutOfICloud(void);
void SRMacOwnPasteboards(void);
void SRMacFocus(void);
void SRMacTakeArguments(void);
NSString *SRMacNoWindow(void);   // that none is open, and why if it is known; nil if one is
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
void SRMacSendWindows(mach_port_t reply);  // the same, for a film
void SRMacInstallUI(JSValue *ui);
void SRMacInstallInput(JSValue *ui);
void SRMacInstallSettings(JSValue *settings);
void SRMacTakeInput(void);
void SRMacNothingCame(NSString *why);      // of the last input
void SRMacNothingTook(NSEvent *key);
void SRMacRefused(NSString *why);          // as well, for what an app doesn't get here
void SRMacRefuseDrag(NSString *why);       // the same, unless the input is only a click, which drops nothing anywhere
BOOL SRMacIsPressed(void);                 // a script's mouse button
// Drag and drop: as long as it has the button, moves and the release go to it and not to the app.
BOOL SRMacDragHasButton(void);
void SRMacDragOver(void);                  // the pointer has moved
void SRMacDrop(BOOL moved);                // NO: after a click, where nobody expects a drop
void SRMacCancelDrag(void);
BOOL SRMacDragIsWaiting(void);             // to tell the app of one of these
void SRMacReleaseInput(void);
void SRMacEndEvent(void);                  // an empty one: only after an event does an undo group close, and a stopped modal loop end
void SRMacPressReturn(void);
NSString *SRMacShortcut(NSString *character, NSEventModifierFlags flags);
// What a click gets to at a point on the screen.
NSWindow *SRMacWindowAt(NSPoint onScreen);
NSView *SRMacViewAt(NSWindow *window, NSPoint onScreen);
void SRMacAimAt(NSWindow *window, CGPoint p);   // the next one at a point of a script's gets to this window, as if it were in front
BOOL SRMacRaise(NSWindow *window);         // to the front and key, as a click on it does; NO if it is
BOOL SRMacIsKey(NSWindow *window);         // or what belongs to it is
// AppKit has places on the screen from the lower left corner of the first display, the window server from its upper left one, and a script
// from that of SRMacBounds().
CGPoint SRMacTurned(CGPoint p);                       // from one of the first two to the other
NSPoint SRMacOnScreen(CGPoint p);                     // from a script's to AppKit's
CGRect SRMacFromScreen(NSRect r, CGPoint origin);     // and back; `origin` is that of SRMacBounds(), which takes a while to ask for
void SRMacInstallAX(JSValue *ax);
void SRMacWake(void);                      // before the app has a window
NSDictionary *SRMacBox(CGRect r);          // as a script has it
CGRect SRMacFrame(id element);             // where a script has it; null: it is nowhere
@class SRWebElement;                       // what SRPageOf(webView) has the elements as
void SRMacWebRefresh(NSArray *webViews, NSString *source, dispatch_block_t done);
NSString *SRMacWebNode(SRWebElement *element);        // tells its DOM node from all others, also those of other pages
NSRect SRMacWebSeen(SRWebElement *element);           // the part of it on the screen that nothing it scrolls in cuts off
NSDictionary *SRMacWebSays(SRWebElement *element);    // what of its record the page knows
BOOL SRMacWebScrollsAt(NSView *webView, NSPoint onScreen);   // a click there gets to the page's scroller
BOOL SRMacWebScroll(id element);                      // into view; NO: it is on no page

void SRMacTakeMenus(void);
void SRMacTakeShortcuts(void);
void SRMacInstallMenus(JSValue *ax);
NSMenuItem *SRMacItemWith(NSString *shortcut, NSMenu *menu);   // a disabled one only if there is no other
NSArray<NSDictionary *> *SRMacOpenMenuItems(void);   // and those of its submenus, as a script has them; nil: none is open
BOOL SRMacIsChoosing(void);                // an item, which hasn't done yet what it does

// What a UI test does to the app, for xctest-mac.dylib, which looks them up (xctest/target.m). A point is on the first display, from its
// upper left corner.
#pragma GCC visibility push(default)
id SRMacTestElementAt(CGPoint p);          // the accessibility element that is seen there, or nil
void SRMacTestMove(CGPoint p);
BOOL SRMacTestPress(CGPoint p, BOOL right, NSUInteger clicks);   // the mouse goes down; NO: there is no window
BOOL SRMacTestDrag(CGPoint p);             // NO: no button is down
BOOL SRMacTestScroll(CGPoint p, int dx, int dy, int phase);   // in pixels; the phase of a gesture on the trackpad, 0: of a wheel
NSString *SRMacTestRefused(void);          // what the app asked for since the last time and doesn't get
NSDictionary *SRMacTestPicture(CGRect r);   // { png, scale } or { error }; empty: all of the first display; off the main thread
void SRMacTestRelease(void);
NSTimeInterval SRMacClickCounts(void);   // for how long the last click still counts as the first one of a double click
NSEventModifierFlags SRMacTestHold(NSEventModifierFlags flags);   // these and no others; which were held before
BOOL SRMacTestKey(NSString *character);    // presses and releases it; NO: there is none
BOOL SRMacTestInsert(NSString *character); // as an input method does; NO: no text has the focus
void SRMacTestWhenTaken(dispatch_block_t then);   // once the app has taken all of that
NSMenu *SRMacOpenMenu(void);               // while it holds up everything else
BOOL SRMacLookInto(NSMenu *menu);          // has a closed one filled; NO: it is open
void SRMacLookAway(NSMenu *menu);          // after that
void SRMacChoose(NSMenuItem *item);        // what a click on it does
#pragma GCC visibility pop
