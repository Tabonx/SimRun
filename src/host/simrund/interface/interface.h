// interface.h — the interface: the SimRun a person opens. It has the menu bar item (menubar.h), the window with all runs
// (hub/hub.h) and the settings (settings.h). It runs no app: servers do (server/simrund.m), and it knows them only by their
// sockets, so quitting it ends nothing.
//
//   SimRun [App.app...]   the interface. There is one per user: a second one hands over to it and exits.
//     --interface         also from a checkout's build, which else opens the published SimRun
//     --quiet             shows nothing by itself (at login, after an update)
//     --login             starts the server for the phone also after a `simrun stop`
//     --behind            shows the runs behind the window in front
//     --settings          shows the settings
#pragma once
#import <Cocoa/Cocoa.h>

int SRRunInterface(int argc, char **argv);
// From the server: shows it, started if need be. `args` as above.
void SROpenInterface(NSArray<NSString *> *args);

// For the parts of the interface.
@interface SRInterface : NSObject <NSApplicationDelegate>
@property (class, readonly) SRInterface *shared;
- (void)showAllRuns:(id)sender;
- (void)showSettings:(id)sender;
- (void)runApp:(id)sender;                  // the launcher, which lives in the server
- (void)settingsChanged;
@end
// An alert that doesn't hold up a quit or a logout, as AppKit's do.
NSAlert *SRAlert(NSString *title, NSString *text);
// `simrun <args>` of the published version, which starts the server when it has to. `done`: what it printed, and nil or why it failed.
void SRSimrun(NSArray<NSString *> *args, void (^done)(NSString *problem));
