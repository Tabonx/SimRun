// builds.h — the apps a person can run: every build that has run in a SkyRoom, as its server noted it (server/record.m), and
// Xcode's. Read from disk, so it needs no server.
#pragma once
#import "appinfo.h"

NS_ASSUME_NONNULL_BEGIN
@interface SRBuild : NSObject
@property (readonly) SRAppInfo *app;
@property (readonly) NSString *path, *name, *identifier;   // the last as its data goes by (containers.h)
@property(readonly, nullable) NSString *configuration;     // "Debug", from the folder Xcode builds in, or nil
@property(readonly, nullable) NSDate *built;
@property(readonly, nullable) NSDictionary *tree;          // its checkout (SRWorkTreeOf), or nil
@property (readonly) NSString *checkoutKey;                // as a run's (hub/presentation.h)
@property (copy) NSString *place;                          // "notes, feature/sync"; +name: tells those of the same name apart
+ (instancetype)buildAtPath:(NSString *)path;
+ (void)name:(NSArray<SRBuild *> *)builds;
@end
NSString *SRDescribeDate(NSDate *_Nullable date); // "Today at 10:31"

@interface SRApp : NSObject
@property (readonly) NSString *identifier, *name;
@property (readonly) NSArray<SRBuild *> *builds;           // the newest first
+ (instancetype)appNamed:(NSString *)name identifier:(NSString *)identifier;   // one without any
@end

@interface SRApps : NSObject
@property(copy, nullable) dispatch_block_t onChange;
@property(readonly, nullable) NSArray<SRApp *> *all; // the last used or built first; nil until they have been read
@property (readonly) BOOL noRuntime;
- (void)lookBeside:(NSSet<NSString *> *)runs;               // the folders with the runs of each SkyRoom. At most every few seconds, off the main thread
- (nullable SRApp *)appWithIdentifier:(nullable NSString *)identifier;
@end

// Notes the build that `run` is of, a record as skyroomd_runs_dir describes it.
void SRNoteBuild(NSDictionary *run);
NS_ASSUME_NONNULL_END
