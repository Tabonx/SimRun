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
@property (nonatomic, readonly) NSArray<NSString *> *inputs;             // the project's files that aren't Swift
@property (nonatomic, readonly) NSString *database;                     // what the service knows about the build folder
@property (nonatomic, readonly) NSArray<NSString *> *projectFiles;       // that describe it: the .xcodeproj's, Package.swift
- (instancetype)initWithFolder:(NSString *)folder;                       // nil if there is none
+ (instancetype)recordingOf:(NSArray<NSString *> *)arguments in:(NSString *)directory;
+ (instancetype)recordingFor:(BOOL (^)(SRRecording *recording))suits;   // the one built last
- (void)used;
- (void)builtSince:(NSDate *)started;   // with success
- (NSString *)outdated;   // why the service can't be asked, nil if it can
// A resource, an Objective-C file, the project: what an app that runs since `started` can't take in. nil if nothing
- (NSString *)changedBesidesSwiftSince:(NSDate *)started;
// After xcodebuild has run: keeps what was recorded if the project didn't change after `started`.
- (void)finishSince:(NSDate *)started;
- (void)forget;
@end
NSString *SRServicePath(void);   // of the Xcode that is selected

// ---- service.m
extern NSString *const SRRecorderName;   // skyroom's name when xcodebuild starts it in the service's place
int SRRecordService(int argc, char **argv);
int SRServeBuilds(NSString *folder);     // the process that keeps the service; its standard input is the socket to accept on

// ---- command.m
// Builds what the recording is of: `status` 0 or not, `seconds`, `diagnostics`, `failed`: what tools that failed said,
// and `xcodebuild`: why it was needed, with its `log`.
NSDictionary *SRBuild(SRRecording *recording);
void SRPrintDiagnostics(NSDictionary *result);
