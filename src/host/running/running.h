// running.h — what runs on this Mac for iOS development, whoever started it: every SkyRoom (each checkout and sandbox has
// its own) with its apps, and the booted simulators. For `skyroom list --all` and the hub window (docs/architecture.md).
//
// All of it is read from the processes themselves, so nothing needs to be registered and nothing goes stale.
#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// This user's processes at one moment. Making it takes about 0.3 ms and never blocks.
@interface SRLook : NSObject
+ (instancetype)now;
- (nullable NSDate *)startOf:(pid_t)pid; // nil: it doesn't run (any more)
- (uint64_t)memoryOf:(pid_t)pid;       // as Activity Monitor counts it
// Of `pid` and everything it started, but for the processes in `without`.
- (uint64_t)memoryOfTree:(pid_t)pid without:(nullable NSIndexSet *)without;
// Every SkyRoom: { pid, socket, place: its checkout or bundle }.
@property (readonly) NSArray<NSDictionary *> *servers;
// The booted simulators, those of other device sets too (test clones, Xcode's previews): { pid: its launchd_sim's, udid,
// set, name, runtime, started }.
@property (readonly) NSArray<NSDictionary *> *simulators;
// More about one of them, in about 8 ms: { memory, apps: [names], appStarted?: when the last of them started, owner?, cwd? }.
// owner and cwd are those of a program that is using it right now: one with its UDID in the arguments, or its name for xcodebuild.
- (NSDictionary *)detailsOfSimulator:(NSDictionary *)simulator;
@property (readonly) BOOL showsSimulators;   // Simulator or Xcode's Device Hub is open, so any of them may have a window
@end

// The SkyRoom.app this program is in, or the one beside build/bin, else nil.
NSString *_Nullable SROwnApp(void);
// The app that `executable` is part of. The server's own bundle is inside it, and its files in Contents/Helpers.
NSString *_Nullable SRAppOf(const char *executable);
// "SkyRoom" or "SkyRoom Dev" (host.mk): what the app is called whose server this program is or starts.
NSString *SRAppName(void);
NSString *_Nullable SRNameOf(NSString *_Nullable app); // the same of any app, or nil
// "Dev", nil for the SkyRoom that people install.
NSString *_Nullable SRAppKind(void);
// How somebody else's `skyroom`, which is the installed one, reaches the server that this program is.
NSString *SRSkyroomCommand(void);

// These two block: call them off the main thread.
// Every SkyRoom, plus { memory, apps: as `list` describes them (server/requests.m) plus memory, error?: why it didn't answer }.
NSArray<NSDictionary *> *SRRunningServers(void);
// One request to the SkyRoom at `socket`, and its (last) answer. One that takes longer than `timeout` seconds is an error, code
// no_answer.
NSDictionary *SRAskServer(NSString *socket, NSDictionary *request, NSTimeInterval timeout);

// The data container of app `ident` in a booted simulator (its UDID or name, or "booted"), and its app groups' by group.
NSString *_Nullable SRSimulatorContainer(NSString *simulator, NSString *ident, NSDictionary<NSString *, NSString *> *_Nullable *_Nullable groups, NSError **error);

// The program behind process `pid`: its closest ancestor (or itself) that isn't a shell or the like, e.g. "claude". An
// agent that is a script goes by its own name, not by "node".
NSString *_Nullable SROwnerOf(pid_t pid);
// Whether what `owner` starts is a person's: a terminal, or SkyRoom's own windows (SR_OWN). All others are agents, nil too.
#define SR_OWN @"SkyRoom"
BOOL SRIsPerson(NSString *_Nullable owner);
// The work tree `path` is in, or for something Xcode built, the project's: { branch?, root: its path, folder: its name,
// repository: that too, or the name of the one a linked work tree belongs to }.
NSDictionary *_Nullable SRWorkTreeOf(NSString *_Nullable path);
// That of a run as `list` describes it: where it was run from, or what it runs. For a macOS app without a look into a closed folder.
NSDictionary *_Nullable SRWorkTreeOfRun(NSDictionary *run);
// Where `run` is from and what tells it apart from `others`, all as `list` or a record describes them (server/requests.m):
// "notes, feature/sync", with its profile if another run of the app is from there too, and if that has the same, with its
// device or pid.
NSString *_Nullable SRRunPlace(NSDictionary *run, NSArray<NSDictionary *> *others);
// A folder as people know it: ~ for the home directory, and the git branch checked out there.
NSString *SRDescribeFolder(NSString *path);
// What tells it apart in a few words: "skyroom, feature/x" for a repository and its branch, else the end of the path.
NSString *SRShortFolder(NSString *path);
NSString *SRDescribeMemory(uint64_t bytes);
NSString *SRDescribeDuration(NSTimeInterval seconds);
NS_ASSUME_NONNULL_END
