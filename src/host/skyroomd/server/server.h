// server.h — what the parts of the SkyRoom host process share (skyroomd.m has the whole picture): a launch request, a
// simns, and SRServer, one class implemented in several files.
//
//   main.m      starts it
//   skyroomd.m  the process's lifecycle, the idle exit
//   menus.m     the menu bar
//   runwindow.m what a run's window says and does
//   launches.m  where each run stands, and who has which profile
//   simns.m     a simns per runtime, and the Mac-side services published in each
//   launch.m    launching an app: its environment, its namespace, its session
//   clients.m   the socket (skyroomd_proto.h)
//   requests.m  every request a client can send; the file of its topic answers it, in -<action>Request:client:
//   run.m       reading a `run` request
//   mac.m       what is different for a macOS app
//   runs.m      the runs there are: list, front, quit
//   screen.m    what a client sees of an app: screenshot, inspect, pick
//   devices.m   the runtimes and device types there are
//   lookup.m    which run a request means
//   system.m    what iOS does to an app: openurl, background, push… (docs/system.md)
//   mark.m      a place that a person marks on an app's screen, for an agent
//   inspector.m the inspector at a run's window, with a tab for each of these:
//   conditions.m what an app runs under, and how a person changes it
//   data.m      what a person does with an app's data
//   detached.m  the requests that take a while: run --detach, relaunch, eval; and the apps' logs
//   record.m    what is kept on disk of each launch and how it ended
//   state.m     saving and restoring an app's data: `skyroom state`
#pragma once
#import <Cocoa/Cocoa.h>
#include <spawn.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <libproc.h>
#include <sys/proc.h>
#include <servers/bootstrap.h>
#include "session/layerstream.h"
#include "session/screenshot.h"
#include "session/session.h"
#include "session/mirrorwindow.h"
#include "session/stateview.h"
#include "session/template.h"
#include "inspector/inspector.h"
#include "device/containers.h"
#include "device/runtime.h"
#include "device/variables.h"
#include "device/environment.h"
#include "crash/crashreport.h"
#include "isolation/isolation.h"
#include "apps/appinfo.h"
#include "apps/appdata.h"
#include "apps/devicebuild.h"
#include "sim2host/pasteboardhost.h"
#include "sim2host/docpickerhost.h"
#include "sim2host/privacyhost.h"
#include "sim2host/motionhost.h"
#include "sim2host/camerahost.h"
#include "hub/watch.h"
#include "interface/shared.h"
#include "inspector/layermirror.h"
#include "inspector/layerscene.h"
#include "inspector/texts.h"
#include "simns_proto.h"
#include "skyroomd_proto.h"
#include "sim2host/gpuhost.h"
#include "pboard.h"
#include "docpicker.h"
#include "privacy.h"
#include "motion.h"
#include "camera.h"
#include "running/running.h"

void SRLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
#define LOG SRLog

@class SRClient, SRMacRun, SRRequest;
// What has a profile, so that nobody else gets it: a run or, if it is nothing but this, the restoring of a state.
@interface SRClaim : NSObject
@property (nonatomic) NSString *identifier;         // what its data goes by: the bundle ID, or a bare binary's name
@property NSString *profile;                       // the app's profile (data container) it runs in; nil = its default one
@property NSString *title;
@property NSDictionary *data;                      // the state (SRStateNamed()) its profile gets before it starts, or none if that has no name; nil: it has it, or keeps its own
@property NSArray<NSString *> *ends;               // the launch IDs of the runs in its profile that may end for `data`, nil: all
@property (readonly) SRRequest *run;               // itself, nil: it is none
- (BOOL)isIn:(NSString *)profile of:(NSString *)ident;
@end

typedef NS_ENUM(NSInteger, SRRunState) {
  SRRunNew,        // its request is being read
  SRRunWaiting,    // it has its profile: its app is converted if it must be, and the runs it takes the place of end
  SRRunStarting,   // waits for the simns of its runtime, then for the app's template
  SRRunRunning,    // its app has a process
  SRRunUsable,     // which has drawn and takes scripts
  SRRunEnded,      // which has exited
  SRRunGivenUp,    // it won't start, and has no profile any more: it is refused once what it waits for is over
  SRRunRefused,    // it never had a process
};
// A launch, from before its app runs until after it has ended.
@interface SRRequest : SRClaim
@property (readonly) SRRunState state;             // -[SRLaunches move:to:] changes it
@property (readonly, getter=isRunning) BOOL running;   // its app has a process
@property (readonly) NSString *launchID;           // never that of another launch
@property NSDictionary *request;                   // the `run` request it came from: a relaunch repeats it
@property (nonatomic, readonly) NSString *owner;   // the program behind it (running.h), nil: not known
@property (nonatomic, readonly) BOOL byPerson;     // it is a person's run, not an agent's
@property NSArray<NSString *> *argv, *env;
@property NSString *cwd, *appPath;
@property NSString *bundleID;                      // the app's (nil for a bare binary)
@property NSString *copiedApp;                     // the bundle (appPath) of an app that runs as a copy (devicebuild.h, maccopy.h)
@property BOOL mac;                                // a macOS app: it has no runtime, no device and no window of SkyRoom's
@property SRMacRun *macRun;                        // what a macOS app has on disk for this run beside its data (maccopy.h)
@property NSArray<NSString *> *lacks;              // what its copy doesn't have
@property NSString *problem;                       // why it is given up or refused
@property NSString *runtimeRoot;                   // the iOS runtime it runs on
@property SRDeviceType *device;                    // the device type it runs as
@property BOOL headless;                           // launched to be driven by scripts, whether or not someone opens its window (skyroom run --headless)
@property SROpening opening;                       // its window, once it has drawn
@property SRRequest *replaces;                     // the one it starts again, until it has a window itself
@property NSArray<NSString *> *pickPresets;        // what its file pickers choose, with no panel (skyroom run --pick)
@property NSArray<NSString *> *writable;           // files and folders it may write if confined (skyroom test)
@property NSString *refusedWith;                   // the error's code when its request can't be met, nil: launch_failed
@property BOOL showsProblem;                       // why it couldn't start is in the window it was to take over
@property SRClient *client;                        // the `skyroom run` that waits for it to end
@property int fd0, fd1, fd2;                       // the app's stdio (-1 = inherit)
- (void)closeOutput;
@property SRSession *session;                      // nil once it has exited
@property SRSession *endedSession;                 // whose window it has then, for as long as that stays open: that one's, or the one it was to take over
@property (readonly) pid_t pid;                     // the app's, also after it has exited
@property NSString *logPath;                       // the file its output goes to, unless that is a client's terminal
@property BOOL logReplaced;                        // a newer run writes to that file now
@property (copy) void (^onMove)(SRRequest *r);     // for whoever launched it: its state has changed. Until it's usable or over
// Runs `block` on the main thread once the app has exited (exitStatus: raw wait(2) status) and is off the running list, or the run is refused.
- (void)afterExit:(dispatch_block_t)block;
- (void)didExit:(int)status;                       // frees the session
@property (readonly) NSNumber *exitStatus;
@property SRCrash *crash;                          // set when it has exited, if it crashed
@property NSDate *started;                          // or once the runs it takes the place of had ended
@property (nonatomic) NSDate *lastUsed;             // when a client last asked for it, or a person clicked or typed in it (launched, if none has)
@property (readonly) NSDate *lastAsked;             // when a client last did, nil: never
- (void)askedFor;                                  // a client does
@property int inspectors;                          // clients that watch its layers
@property NSMutableDictionary *record;             // what record.m keeps of it
@property NSString *endedBecause;                  // why SkyRoom ended it, if nobody asked for that
@property BOOL wasQuit;                      // SkyRoom ended it, asked to
@property id nextDate;                       // the app's date that a person has chosen for its next launch, NSNull: the Mac's; nil: as it was
@property BOOL macClipboard;                 // it was launched with pasteboards of its own, and a person in control has given it the Mac's
@end

// Every run from when it has its profile, and the restores under way.
@interface SRLaunches : NSObject
@property (readonly) NSArray<SRRequest *> *running;      // in the order they started
@property (readonly) NSArray<SRRequest *> *unfinished;   // these, and those that haven't started yet
@property (readonly) NSArray<SRRequest *> *ended;        // the last ones, in the order they ended: their logs and why (`skyroom logs`, `relaunch`)
@property (readonly, getter=isBusy) BOOL busy;
- (BOOL)move:(SRRequest *)r to:(SRRunState)state;       // NO, and nothing changes, if it can't come from where it is
- (void)giveUp:(SRRequest *)r because:(NSString *)why;   // ends its app, or it won't start; nil: goes on
// Gives `c` its profile until it is over, or returns what is in its way. An app runs once in a profile, but for the runs that a
// client waits for: `skyroom test` runs an app side by side in one.
- (SRClaim *)hold:(SRClaim *)c;
- (void)letGo:(SRClaim *)restore;
- (NSArray<SRRequest *> *)endingFor:(SRClaim *)c;       // before it can have its profile
- (BOOL)isUsed:(NSString *)profile of:(NSString *)ident;
@end

// One `simns --serve`: the launchd_sim stand-in for the apps on one runtime, and that runtime's shared daemons.
@interface SRSimns : NSObject
@property NSString *root;
@property mach_port_t ctlPort;   // our receive port: simns sends SIMNS_MSG_HELLO here
@property mach_port_t control;   // simns's control port (send right); set once it said hello
@property pid_t pid;
@property dispatch_source_t ctlSource, exitSource;
@property NSMutableArray<dispatch_block_t> *waiting;   // for it to be up
@property NSDictionary *location;   // what its apps get as theirs, as in protocol.h SR_MSG_CONDITIONS; nil: none
@end
// The send right `name` has in a simns's global namespace (launching its daemon, if it has one), or MACH_PORT_NULL.
mach_port_t SRSimnsLookUp(mach_port_t control, const char *name);

@interface SRServer : NSObject <NSApplicationDelegate> {
 @package
  BOOL _ending;                  // asked to by a client, by a signal, or idle: a person's Quit only closes the windows
  NSHashTable<NSWindow *> *_hidden;   // open while SkyRoom is hidden, when no window says so itself
  NSMutableDictionary<NSString *, SRSimns *> *_simns;   // by runtime root
  dispatch_source_t _listenSource, _sigSource;
  int _listenFd;
  NSString *_socketPath;
  SRLaunches *_runs;
  NSMutableSet<NSString *> *_discarded;   // containers deleted while this cfprefsd runs
  NSMutableDictionary<NSString *, NSNumber *> *_copiedFor;   // container -> the capture that is to run apps in it: its pid
  SRTemplates *_templates, *_helperTemplates;   // of the apps, and of what runs beside them
  NSTimer *_idleTimer;
  NSMenuItem *_quitAppItem;   // names the app whose window is key
  NSString *_dockIcon;        // the app whose icon SkyRoom has in the Dock
  SRPasteboardHost *_pasteboard;
  mach_port_t _pasteboardPort;
  SRDocumentPickerHost *_docPicker;
  mach_port_t _docPickerPort;
  SRPrivacyHost *_privacy;
  mach_port_t _privacyPort;
  SRMotionHost *_motion;
  mach_port_t _motionPort;
  SRCameraHost *_camera;
  mach_port_t _cameraPort;
  BOOL _gpuStarted;
  mach_port_t _iosurfacePort, _metalPort;
  mach_port_t _audioPort;
  dispatch_source_t _audioDeath;
}
- (BOOL)inUse;                       // by a run, or a window other than that of a run that has ended
- (void)end;                         // every app, and this process
- (void)scheduleIdleCheck;
- (NSArray<NSWindow *> *)openWindows;
- (void)stopSimDaemonsNamed:(NSString *)name;   // they write what they hold; simns starts them again when needed
@end

@interface SRServer (Menus)
- (void)buildMenus;
- (void)updateQuitItem:(NSWindow *)key;
- (NSArray<SRRequest *> *)requestsWithWindow;   // ended ones too
- (SRRequest *)requestForWindow:(NSWindow *)w;
- (SRRequest *)requestFor:(id)menuItem;         // the run it is about
- (void)addItem:(NSString *)title action:(SEL)action key:(NSString *)letter to:(NSMenu *)menu;   // with ⌥⌘; for the run in front, or of the menu's window
- (void)quitRun:(SRRequest *)r;                  // both ask first if that takes it from someone
- (void)relaunchRun:(SRRequest *)r;
- (NSString *)whatEndingTakes:(SRRequest *)r;   // from someone, nil: nothing
- (void)updateDockIcon;              // that of the app whose window is in front
@end

@interface SRServer (RunWindow)
- (void)prepareWindowOf:(SRRequest *)r;          // its session has been made
- (void)nameWindows;                             // what tells a run apart changes with the others
- (void)showEndOf:(SRRequest *)r;
- (void)show:(NSString *)problem startingAgain:(SRRequest *)r;
- (void)controlChanged:(NSNotification *)n;
- (NSString *)describeForAgent:(SRRequest *)r;
- (void)copyForAgentOf:(SRRequest *)r;
- (void)copy:(NSString *)mark forAgentOf:(SRRequest *)r;   // `mark`, and then the run; nil: what is selected in the tab Layers
@end

@interface SRServer (Mark)
- (void)markOn:(SRRequest *)r;   // ends it if a person is marking already
@end

@interface SRServer (Screen)
- (SRDocumentPickerHost *)docPicker;
@end

@interface SRServer (Simns)
- (SRSimns *)simnsForRoot:(NSString *)root;
- (void)when:(SRSimns *)ns up:(dispatch_block_t)block;   // once it has said hello, or died before
- (mach_port_t)newNamespaceIn:(SRSimns *)ns container:(NSString *)container;
@end

@interface SRServer (Launch)
- (NSArray<NSString *> *)environmentFrom:(NSArray<NSString *> *)base for:(SRRequest *)r extraLibrary:(NSString *)extra
                               overrides:(NSDictionary<NSString *, NSString *> *)overrides;
// The way of every launch, unless something is in its way (-[SRLaunches hold:]): returns that. It goes on only after
// this has returned, and nothing ends or is lost before `r` can run.
- (SRClaim *)prepare:(SRRequest *)r;
- (NSString *)whyNot:(SRClaim *)c besides:(SRClaim *)other;   // which is in its way
- (void)makeWayFor:(SRClaim *)c then:(dispatch_block_t)done;   // which has its profile
- (void)run:(SRRequest *)r inCopy:(NSString *)copy;   // from now on, if there is one
- (void)appsChanged;                       // one started, got ready, got a window or ended
- (void)launch:(SRRequest *)r from:(SRTemplate *)launchTemplate;   // nil: spawns it
- (NSString *)runtimeProblemFor:(SRRequest *)r;   // why it can't run on its runtime, or nil
- (void)refuse:(SRRequest *)r because:(NSString *)why;   // one that is new or given up
// Starts what the `run` request asks for. `before` is quit first, and gives it its window's place. `done` is told how that went;
// without one a person is, on the Mac.
- (void)start:(NSDictionary *)request replacing:(SRRequest *)before opening:(SROpening)opening then:(void (^)(SRRequest *r, NSString *problem))done;
- (void)couldNotStart:(SRRequest *)r because:(NSString *)err;   // says so in the window that `r` was to have
@end

BOOL SRIsAskedByOwn(NSDictionary *run);   // by a person in SkyRoom's windows
BOOL SRHasTests(NSDictionary *run);   // whether the `run` request is one of `skyroom test`
@interface SRServer (Mac)
- (NSString *)prepareMacRun:(SRRequest *)r request:(NSDictionary *)d;   // why it can't run, or nil
- (void)copyMacAppOf:(SRRequest *)r then:(dispatch_block_t)done;
- (NSString *)spawnMac:(SRRequest *)r;       // which has its session; why it can't, or nil
- (void)endMac:(SRRequest *)r;               // it has ended, or won't start: deletes what it had on disk beside its data
- (NSDictionary *)onlyForIOS:(NSString *)what app:(NSString *)app;   // the error for an app that is a macOS one
@end

// An error reply (skyroomd_proto.h): `code` is one of its stable names.
NSDictionary *SRError(NSString *code, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
NSString *SRString(NSDictionary *d, NSString *key);     // a non-empty string, or nil
NSString *SRRuntimeSpec(NSDictionary *request);         // the runtime that a request names, or its client's SKYROOM_RUNTIME_ROOT
SRRuntime *SRRuntimeFor(NSDictionary *request);         // that one, else the default one
NSString *SRNoRuntime(NSString *spec);                  // why there is no iOS runtime for `spec` (nil: the default one)
double SRSeconds(NSDictionary *d, NSString *key, double otherwise);

// A client waiting for an answer that takes a while. Main thread, but for -send: and -finish:, which any may call.
@interface SRClient : NSObject
- (instancetype)initWithSocket:(int)sock stdio:(const int[3])fds;   // the client's stdio, which it owns; -1: none
- (BOOL)giveStdioTo:(SRRequest *)r;         // NO: it hasn't got all three
- (instancetype)initForPerson:(void (^)(NSDictionary *reply))reply;   // no program: a person in a window. Gets the last message, on the main thread
@property (readonly, getter=isPerson) BOOL person;
@property (copy) dispatch_block_t onGone;   // it hung up before -finish: (Ctrl-C, or it was killed)
@property (copy) NSDictionary *subject;     // is in the last message, whatever that says: the run made for the client
- (void)send:(NSDictionary *)message;
- (void)finish:(NSDictionary *)message;     // the last one: later calls do nothing
- (void)flush;                              // returns once all that has been sent
@end

@interface SRServer (Detached)
- (void)runDetached:(NSDictionary *)d client:(SRClient *)client replacing:(SRRequest *)before;
- (void)relaunchRequest:(NSDictionary *)d client:(SRClient *)client;
- (void)evalRequest:(NSDictionary *)d client:(SRClient *)client;
- (NSDictionary *)describeExit:(SRRequest *)r;   // { exit, log? } (skyroomd_proto.h)
- (NSString *)openLogOf:(SRRequest *)r;          // its output goes to a file from the start; or why it can't
- (void)quit:(SRRequest *)r after:(pid_t)pid;    // when process `pid` ends (0: none)
- (void)tell:(SRClient *)client goneApp:(SRRequest *)r when:(NSString *)when;   // once it is known why
@end

// profiles.m
BOOL SRDiscard(NSString *path);   // moves what is there out of the way and deletes it in its own time; NO, with errno, if it is still there
// Puts what is at each value at its key and the other way round, nothing for what isn't there, and then runs `last`. All of
// it, or why not: then everything is where it was.
NSString *SRReplace(NSDictionary<NSString *, NSString *> *replacements, NSString *(^last)(void));
NSString *SRContainerOf(SRClaim *c);   // its data container
@interface SRServer (Profiles)
- (void)willUseContainerOf:(SRRequest *)r;
- (void)didUseContainerOf:(SRRequest *)r;
- (NSDictionary *)noProfile:(NSString *)name of:(NSString *)ident;   // the error, with those there are
- (NSString *)deleteContainerOf:(NSString *)ident profile:(NSString *)profile;   // in which it doesn't run; or why it can't
- (void)deleteUnusedProfiles;
- (void)deleteOldCaches;
@end

@interface SRServer (Record)
- (void)record:(SRRequest *)r;       // as it stands: once it runs, once it has ended, once it is known why
- (void)recordPictureOf:(SRRequest *)r;
- (void)flushRecords;                // returns once all that is on disk
@end

@interface SRServer (State)
- (NSString *)identifierOf:(NSString *)app error:(NSDictionary **)err;   // the bundle ID of an app given in any way, or nil
- (NSString *)identifierFor:(NSDictionary *)d profile:(NSString **)profile error:(NSDictionary **)err;
- (NSDictionary *)copyProfile:(NSString *)profile of:(NSString *)ident to:(NSArray<NSString *> *)names;
- (NSDictionary *)saveState:(NSString *)name of:(NSString *)ident profile:(NSString *)profile;   // or an error
- (NSString *)deleteState:(NSString *)name of:(NSString *)ident;   // or why it can't
- (NSString *)giveDataTo:(SRClaim *)c;   // `data`, while nothing runs in its profile; or why it can't
@end

@interface SRServer (Data)
- (BOOL)mayChangeDataOf:(SRRequest *)r;                          // a person, at its window
- (void)changeData:(NSDictionary *)change of:(SRRequest *)r;     // as inspector/data.h has it
@end

@interface SRServer (System)
- (void)systemRequest:(NSDictionary *)d client:(SRClient *)client;
@end
NSDictionary<NSString *, NSString *> *SRLaunchVariables(NSDictionary *run);   // for a `run` request with `launch`
void SRCopySchemeStore(NSString *app, NSString *container);                   // to SR_SCHEME_STORE, or removes that

@interface SRServer (Conditions)
// How many of the Mac's seconds app.waitForIdle() takes in it at most: 2, more while its clock is slow (core.js).
- (NSTimeInterval)longestWaitOf:(SRRequest *)r;
- (void)conditionsChanged:(NSNotification *)n;
- (void)apply:(NSDictionary *)change to:(SRRequest *)r;          // as conditionrows.h has it; for a person in control
- (void)tell:(NSString *)what why:(NSString *)why in:(SRSession *)session;   // a person, at its window
- (NSDictionary *)conditionsOf:(SRRequest *)r;                   // as it would answer `conditions`; or its last ones
- (NSDictionary *)requestAgain:(SRRequest *)r;                   // its `run` request, with what it runs under now
- (NSDictionary *)requestAsLaunched:(SRRequest *)r;              // the one before a person started it again so
- (void)addConditionsTo:(NSMenu *)menu;
- (BOOL)validateConditions:(NSMenuItem *)item of:(SRRequest *)r;
@end

NSArray<NSString *> *SRValuesOf(NSArray<NSString *> *env, NSString *name);   // of a variable, as often as it is there

@interface SRServer (Inspector)
- (void)refreshInspectors;
- (void)toggleInspectorOf:(SRRequest *)r;                        // with the tab that was shown last
- (void)toggle:(SRInspectorTab)tab of:(SRRequest *)r;            // closes the inspector if it shows that one
- (void)addTabsTo:(NSMenu *)menu;
- (void)validateTab:(NSMenuItem *)item of:(SRRequest *)r;
@end

@interface SRServer (Lookup)
- (NSArray<SRRequest *> *)runsNamed:(NSString *)spec;   // running and ended
- (NSSet<NSString *> *)identifiersRunningAs:(NSString *)spec profile:(NSString *)profile;
- (SRRequest *)runWithID:(NSString *)launchID;           // running or ended
// The running one a request means, for the client to use it.
- (SRRequest *)instanceFor:(NSDictionary *)d client:(SRClient *)client;   // nil: the client has been told why
- (SRRequest *)instanceFor:(NSDictionary *)d client:(SRClient *)client error:(NSDictionary **)err;
- (SRRequest *)instanceToLookAt:(NSString *)spec profile:(NSString *)profile error:(NSDictionary **)err;   // which is no use
// `ended`: with none running, the one that exited last among those it names. Several running are ambiguous, and have none.
- (SRRequest *)instanceToLookAt:(NSString *)spec profile:(NSString *)profile ended:(SRRequest **)ended error:(NSDictionary **)err;
@end

@interface SRServer (Clients)
- (BOOL)startListening;
- (void)stopListening;
@end

@interface SRServer (Runs)
- (NSDictionary *)describeInstance:(SRRequest *)r;
- (NSString *)systemOf:(SRRequest *)r;   // "iOS 27.3 (24C64)", "macOS 27.3.1"
- (NSString *)misfitsOf:(SRRequest *)r;   // what it may have to do without as its system isn't one that SkyRoom knows, or nil
- (NSArray<NSString *> *)lacksOf:(SRRequest *)r;   // that, and what its copy doesn't have, or nil
@end

@interface SRServer (Run)
- (NSString *)prepareClientRun:(SRRequest *)r request:(NSDictionary *)d;   // whose types have been checked; why it can't run, or nil
@end
