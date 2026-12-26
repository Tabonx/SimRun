// watch.h — what the hub shows: everything running.h finds, kept true while it watches, with what the hub has done about
// it. No views here, so tests can watch without a window. Main thread only; nothing in it blocks.
//
// Once a second it looks at the process table, which can't hang and takes under a millisecond: what isn't there any more
// has ended, whatever a SimRun or a simulator says or doesn't. The SimRuns tell it when one of their apps starts or
// gets ready (SIMRUND_CHANGED); each is asked on its own, so one that hangs holds up nothing. So are the pictures.
#pragma once
#import <Cocoa/Cocoa.h>

extern NSTimeInterval kSRLeftBehind;   // 15 min; what nobody has used for so long may be stopped with the rest

typedef NS_ENUM(NSInteger, SRThingState) {
  SRThingBooting,    // simulators
  SRThingRunning,
  SRThingStopping,   // asked to by the hub, or a simulator by anyone
  SRThingEnded,      // stays on for a few seconds: agents start the same app again and again, in one card then
};

// An app or a simulator.
@interface SRThing : NSObject
@property (readonly) NSString *identifier;   // stays the same when the app is started again in the same profile
@property (readonly) BOOL simulator;
@property (readonly) pid_t pid;              // the app's, or the simulator's launchd_sim's
@property (readonly) NSString *instance;     // what its SimRun knows the app's run by
@property (readonly) NSDictionary *info;     // as SimRun's `list` describes the app, or as running.h does the simulator with its details
@property (readonly) uint64_t memory;
@property (readonly) SRThingState state;
@property (readonly) BOOL overdue;           // it has been stopping for too long: -force: ends it
@property (readonly) NSString *problem;      // why it couldn't be stopped or opened, till the next try
@property (readonly) CGImageRef picture;
@property (readonly) NSString *noPicture;    // why there is none
// For how long there has been no sign of anyone using it; under a minute counts as in use. A simulator doesn't tell when
// it was used: its start, that of its newest app and programs seen with its UDID do.
@property (readonly) NSTimeInterval unused;
@property (readonly) BOOL inUse, leftBehind;   // leftBehind: surely not in use, has no window, and that for kSRLeftBehind
@property (readonly) NSString *user, *userFolder;   // the program that started the app, or was last seen using the simulator
@property (readonly) BOOL usedNow;             // a program is using the simulator right now
@property (readonly) BOOL mayHaveWindow;       // of a simulator: Simulator or Xcode's Device Hub is open
@end

// A SimRun with its apps, or the simulators.
@interface SRThings : NSObject
@property (readonly) NSString *identifier;
@property (readonly) NSDictionary *server;     // { pid, socket, place }; nil: the simulators
@property (readonly) NSArray<SRThing *> *all;
@property (readonly) uint64_t memory;          // the SimRun's own, or all the simulators'
@property (readonly) BOOL answers, stopping, overdue;
@end

@interface SRWatch : NSObject
@property (nonatomic) BOOL watching;           // costs nothing while NO
@property (copy) dispatch_block_t onChange;    // something in `groups` has changed, about once a second at most, or at once when it matters
@property (copy) BOOL (^wantsPicture)(SRThing *thing);   // nil: of everything
@property (copy) BOOL (^sees)(NSDictionary *found);      // which SimRuns and simulators (running.h) there are for it; nil: all
@property (readonly) BOOL ready;               // it has looked, and every SimRun has answered or had its time
@property (readonly) NSArray<SRThings *> *groups;        // the simulators first, then the SimRuns by age: so what is there stays put
@property (readonly) NSArray<SRThing *> *leftBehind;
- (void)look;                                  // now
- (void)stop:(SRThing *)thing;                 // quits the app, or shuts the simulator down. Fine if it has ended already
- (void)force:(SRThing *)thing;                // kills what doesn't end
- (void)stopServer:(SRThings *)server;         // with its apps
- (void)forceServer:(SRThings *)server;
- (void)stopLeftBehind:(NSArray<SRThing *> *)things;   // those of `things` that, asked again, still are
- (void)thing:(SRThing *)thing failed:(NSString *)problem;   // shown with it, unless it has ended meanwhile
@end
