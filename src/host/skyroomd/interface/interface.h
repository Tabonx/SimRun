// interface.h — the interface: the SkyRoom a person opens. It has the menu bar item (menubar.h), the window with all runs
// (hub/hub.h) and the settings (settings.swift). It runs no app: servers do (server/skyroomd.m), and it knows them only by their
// sockets, so quitting it ends nothing.
//
//   SkyRoom [App.app...]  the interface, which has these run. There is one per user: a second one hands over to it and exits.
//     --interface         nothing: login items have it
//     --quiet             shows nothing by itself (at login, after an update)
//     --behind            shows the runs behind the window in front
//     --settings          shows the settings
//     --run               asks which app to run (run/chooser.swift)
//     --relaunch=<launch ID>,<socket>   the Run sheet of that run, which its SkyRoom then replaces
#pragma once
#import "shared.h"

NS_ASSUME_NONNULL_BEGIN
int SRRunInterface(int argc, char *_Nonnull *_Nonnull argv);

// For the parts of the interface.
@class SRRun;
@interface SRInterface : NSObject <NSApplicationDelegate>
@property (class, readonly) SRInterface *shared;
- (void)showAllRuns:(nullable id)sender;
- (void)showSettings:(nullable id)sender;
- (void)runApp:(nullable id)sender;         // asks which
- (void)runWith:(SRRun *)run;               // its Run sheet
- (void)runFiles:(NSArray<NSString *> *)files;
- (void)sayNoRuntime;
- (void)openXcode:(nullable id)sender;
- (void)settingsChanged;
@property int busy;                         // with something that a person waits for: it doesn't quit
- (void)settle;                             // quits if there is nothing to show
@end
extern NSString *const SRGetRuntime;          // how to get a missing iOS runtime
// `skyroom <args>` of the published version, which starts the server when it has to. `done`: what it printed, and nil or why it failed.
void SRSkyroom(NSArray<NSString *> *args, void (^done)(NSString *_Nullable problem));
NS_ASSUME_NONNULL_END
