// interface.h — the interface: the SimRun a person opens. It has the menu bar item (menubar.h), the window with all runs
// (hub/hub.h) and the settings (settings.h). It runs no app: servers do (server/simrund.m), and it knows them only by their
// sockets, so quitting it ends nothing.
//
//   SimRun [App.app...]   the interface, which has these run. There is one per user: a second one hands over to it and exits.
//     --interface         also from a checkout's build, which else opens the published SimRun
//     --quiet             shows nothing by itself (at login, after an update)
//     --login             starts the server for the phone also after a `simrun stop`
//     --behind            shows the runs behind the window in front
//     --settings          shows the settings
//     --run               asks which app to run (run/chooser.h)
//     --relaunch=<launch ID>,<socket>   the Run sheet of that run, which its SimRun then replaces
#pragma once
#import <Cocoa/Cocoa.h>

int SRRunInterface(int argc, char **argv);
// From the server: shows it, started if need be. `args` as above.
void SROpenInterface(NSArray<NSString *> *args);

// For the parts of the interface.
@class SRRun;
@interface SRInterface : NSObject <NSApplicationDelegate>
@property (class, readonly) SRInterface *shared;
- (void)showAllRuns:(id)sender;
- (void)showSettings:(id)sender;
- (void)runApp:(id)sender;                  // asks which
- (void)runWith:(SRRun *)run;               // its Run sheet
- (void)runFiles:(NSArray<NSString *> *)files;
- (void)showKeychainOf:(NSString *)app;     // a bundle ID, nil: of all
- (void)sayNoRuntime;
- (void)openXcode:(id)sender;
- (void)settingsChanged;
@property int busy;                         // with something that a person waits for: it doesn't quit
- (void)settle;                             // quits if there is nothing to show
@end
extern NSString *const SRGetRuntime;          // how to get a missing iOS runtime
// An alert that doesn't hold up a quit or a logout, as AppKit's do.
NSAlert *SRAlert(NSString *title, NSString *text);
// Its first button, `verb`, deletes something. Return takes the second instead: `instead`, or Cancel if that is nil.
NSAlert *SRDeletingAlert(NSString *title, NSString *text, NSString *verb, NSString *instead);
// `simrun <args>` of the published version, which starts the server when it has to. `done`: what it printed, and nil or why it failed.
void SRSimrun(NSArray<NSString *> *args, void (^done)(NSString *problem));
