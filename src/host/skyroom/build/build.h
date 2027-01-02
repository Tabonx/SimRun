// skyroom build — what xcodebuild builds, without xcodebuild: it is recorded talking to Xcode's build service, and from
// then on the service is asked again, by a process that keeps it running (docs/build.md).
#pragma once
#import "../client.h"
#import "../reload/reload.h"

// ---- recording.m: one xcodebuild command, by its arguments and the directory it runs in
@interface SRRecording : NSObject
@property (nonatomic, readonly) NSString *folder;                       // its files, a short path: a socket is in it
@property (nonatomic, readonly) NSArray<NSString *> *arguments;
@property (nonatomic, readonly) NSString *directory;
@property (nonatomic, readonly) NSDictionary<NSString *, id> *messages;   // service.m; nil before a build was recorded
@property (nonatomic, readonly) NSDictionary<NSString *, id> *request;    // the build, as xcodebuild asked for it
@property (nonatomic, readonly) NSString *root;                         // the folder of the project or package, nil before a build
@property (nonatomic, readonly) NSString *products;                     // Build/Products
@property (nonatomic, readonly) NSDictionary<NSString *, NSString *> *folders;   // `products`, `derived` and the `platform`, also while xcodebuild records anew
- (BOOL)builds:(NSString *)app;                                          // whether it can be from there
@property (nonatomic, readonly) NSArray<NSString *> *inputs;             // the project's files that aren't Swift
@property (nonatomic, readonly) NSString *database;                     // what the service knows about the build folder
@property (nonatomic, readonly) NSArray<NSString *> *projectFiles;       // that describe it: the .xcodeproj's, Package.swift
- (instancetype)initWithFolder:(NSString *)folder;                       // nil if there is none
+ (instancetype)recordingOf:(NSArray<NSString *> *)arguments in:(NSString *)directory;
+ (NSArray<SRRecording *> *)all;                                         // the one built last first
- (void)beginsAt:(NSDate *)started;
- (void)used;
- (NSDictionary<NSString *, NSDictionary *> *)written;
- (void)builtSince:(NSDate *)started written:(NSDictionary<NSString *, NSDictionary *> *)before;   // with success, `written` before it
@property (nonatomic, readonly) NSArray<NSDictionary *> *scripts;         // scripts.m
@property (nonatomic, readonly) NSDate *began;   // the last build that succeeded, or the first one if none has
@property (nonatomic, readonly) NSDate *ended;   // the last build
- (NSString *)outdated;   // why the service can't be asked, nil if it can
// A resource, an Objective-C file, the project: what an app that runs since `started` can't take in. nil if nothing
- (NSString *)changedBesidesSwiftSince:(NSDate *)started;
- (BOOL)lacks:(NSString *)source;   // a file that appeared in a folder of the project since it was recorded
- (NSString *)touchedAgain;   // a file of the project that changed during each of the last two builds, if `changedBesidesSwiftSince:` has nothing
- (NSDictionary *)project;
// After xcodebuild has run: keeps what was recorded. The service can be asked if the project didn't change after `started` and is as `before`.
- (void)finishSince:(NSDate *)started before:(NSDictionary *)before;
- (void)failed;   // that build, and nothing was recorded
- (void)forget;
@end
NSString *SRServicePath(void);   // of the Xcode that is selected

// ---- scripts.m: those that the scheme runs before and after a build
// A file of `directory` runs with what it prints in `log`. SIGINT and SIGTERM are passed on to it and set SRStopped.
int SRRunLogged(NSArray<NSString *> *command, NSString *directory, NSDictionary<NSString *, NSString *> *environment, NSString *log);
extern volatile sig_atomic_t SRStopped;
// From the log of an xcodebuild that this process ran: `title`, `text`, `when` (before, after, always: also after a build that failed), `settings`:
// whether it gets those of a target, and its environment: `set`, `before`, `unset`. nil and the problem if they can't be repeated.
NSArray<NSDictionary *> *SRSchemeScripts(NSXMLDocument *scheme, NSString *log, NSString **problem);
int SRRunScript(NSDictionary *script, BOOL failed, NSString *log);   // `failed`: the build before it

// ---- service.m
extern NSString *const SRRecorderName;   // skyroom's name when xcodebuild starts it in the service's place
int SRRecordService(int argc, char **argv);
int SRServeBuilds(NSString *folder);     // the process that keeps the service; its standard input is the socket to accept on

// ---- linker.m
// `diagnostics` with the symbols and libraries that a linker misses or finds twice, and where, from all that it `said`.
NSArray<NSDictionary *> *SRExplainLinker(NSArray<NSDictionary *> *diagnostics, NSString *said);

// ---- command.m
// Builds what the recording is of: `status` 0 or not, `seconds`, `diagnostics`, `failed`: what tools that failed said,
// and `xcodebuild`: why it was needed, with its `log`.
NSDictionary *SRBuild(SRRecording *recording);
void SRPrintDiagnostics(NSDictionary *result);
