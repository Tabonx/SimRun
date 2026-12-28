// watch.h — the runs on this Mac, from the process table and each server's socket. Main thread only.
#pragma once
#import <Cocoa/Cocoa.h>

extern NSTimeInterval kSRLeftBehind;

typedef NS_ENUM(NSInteger, SRThingState) {
  SRThingBooting,
  SRThingRunning,
  SRThingStopping,
  SRThingEnded,
};

@class SRThings;
@interface SRThing : NSObject
@property(readonly) NSString *identifier; // never reused, even on relaunch
@property(readonly, weak) SRThings *group;
@property(readonly) BOOL simulator;
@property(readonly) pid_t pid;
@property(readonly) NSString *instance; // nil in a SimRun of another version, whose runs are only listed
@property(readonly) NSDictionary *info;
@property(readonly) uint64_t memory;
@property(readonly) SRThingState state;
@property(readonly) BOOL overdue;
@property(readonly) NSString *problem;
@property(readonly) CGImageRef picture;
@property(readonly) NSString *noPicture;
@property(readonly) NSTimeInterval unused;
@property(readonly) BOOL inUse, leftBehind, agent, needsConfirmation, canQuit, canOpen;
@property(readonly) NSString *userFolder;
@property(copy) NSString *checkoutFolder; // " (work/atlas)" while another checkout has the same name
@property(readonly) BOOL usedNow, mayHaveWindow;
+ (instancetype)ended:(NSDictionary *)record;
@end

@interface SRThings : NSObject
@property(readonly) NSString *identifier;
@property(readonly) NSDictionary *server; // nil for simulators
@property(readonly) NSArray<SRThing *> *all;
@property(readonly) BOOL answers, answered, stopping;
@property(readonly) NSDate *lastAnswer;
@property(readonly) NSString *runs;
@end

@interface SRWatch : NSObject
@property(nonatomic) BOOL watching;
@property BOOL calm; // looks once a minute, and when a server says that something has changed. Set it first
@property(copy) dispatch_block_t onChange;
@property(copy) BOOL (^wantsPicture)(SRThing *thing);
@property(copy) BOOL (^sees)(NSDictionary *found);
@property(readonly) BOOL ready;
@property(readonly) NSArray<SRThings *> *groups;
@property(readonly) NSArray<SRThing *> *leftBehind;
- (void)look;
- (void)askAll;
- (void)open:(SRThing *)thing;
- (void)stop:(SRThing *)thing;
- (void)stopUnused:(NSArray<SRThing *> *)things kept:(void (^)(NSArray<SRThing *> *))kept;
- (void)force:(SRThing *)thing;
- (void)forceServer:(SRThings *)server;
- (void)recheck:(NSArray<SRThing *> *)things then:(dispatch_block_t)block;
@end
