// skyroom reload — compiles the Swift files that changed and hands them to the app's reload module (hot-reload.md).
#pragma once
#import "../client.h"

// ---- tool.m
int SRTool(NSArray<NSString *> *arguments, NSData **output, NSString **errors);   // its exit status; -1: it can't run
NSDate *SRModified(NSString *path);
NSString *SRLaunchDirectory(pid_t pid, NSDate *started);   // for what one process of the app loads
NSString *SRCacheDirectory(NSString *name);

// ---- module.m: a Swift module of the app, compiled the way its last build did
@interface SRModule : NSObject
@property (nonatomic, readonly) NSString *name;
@property (nonatomic, readonly) NSArray<NSString *> *sources;   // those that are there
@property (nonatomic, readonly) NSSet<NSString *> *imported;   // the names of all modules it is compiled against
@property (nonatomic) NSDictionary<NSString *, NSString *> *inputs;   // files that are read in the place of its sources
// By the directory its object files are in (an Xcode build), or by a swiftc command. nil: *error says why
+ (instancetype)moduleWithObjects:(NSString *)directory error:(NSString **)error;
+ (instancetype)moduleWithCommand:(NSString *)command error:(NSString **)error;
- (void)addSource:(NSString *)source;
// NO: *errors is what the compiler said
- (BOOL)compile:(NSDictionary<NSString *, NSString *> *)objects errors:(NSString **)errors;
- (BOOL)isOlderThan:(NSDate *)date;   // none of its sources was changed since
- (BOOL)emitInterfaceTo:(NSString *)file errors:(NSString **)errors;
- (void)useInterface:(NSString *)file of:(NSString *)name;
@end

// ---- final.m
// `source` with the methods and properties of these names made final, which keeps them out of their classes' method
// tables. `members`: "Type.name". nil if one isn't there.
NSData *SRMakeFinal(NSString *source, NSSet<NSString *> *members);

// ---- names.m
NSString *SRDemangle(NSString *symbol);
NSString *SRTypeName(NSString *descriptor);   // of a "nominal type descriptor for" symbol and the like
NSArray<NSString *> *SRDeclarations(NSArray<NSString *> *symbols, NSSet<NSString *> *modules);   // as the source of these modules calls them
