// run.h — a run that a person starts from the interface: the SimRun that is to have it does the work, over its socket.
#pragma once
#import "apps/builds.h"
#import "options.h"

@interface SRRun : NSObject
@property SRBuild *build;
@property (copy) NSString *profile;                        // nil: the default one
@property SRRunOptions *options;                           // nil: those kept for the profile
@property BOOL empty;                                      // the profile loses its data first,
@property (copy) NSString *state;                          // or gets that of this saved state (server/state.m)
@property (copy) NSArray<NSString *> *ends;                // the runs in the profile that a person let end for it (question.h)
@property (copy) NSString *replaces, *socket;              // the run whose window it takes over, and its SimRun; nil: a new run in ours
+ (instancetype)runOf:(SRBuild *)build;
- (void)start;                                             // says it if that fails
- (void)open:(NSString *)launchID;                         // the window of the run that has the profile
@end

NSString *SROwnSocket(void);
// One request to the SimRun that the interface belongs to, which starts if none runs. The reply comes on the main thread.
void SRAskOwn(NSDictionary *request, void (^done)(NSDictionary *reply));
