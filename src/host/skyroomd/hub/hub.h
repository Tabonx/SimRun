#pragma once
#import "watch.h"
#import "apps/builds.h"

@class SRRun;

NS_ASSUME_NONNULL_BEGIN
extern NSNotificationName const SRHubShowedCrash; // its details. The object is the launch ID

@interface SRHub : NSObject
+ (instancetype)shared;
- (instancetype)initWithWatch:(SRWatch *)watch;
- (void)showInFront:(BOOL)front;
- (void)reviewUnused;
- (void)showEnded:(NSString *)launchID; // the details of that run
- (void)chooseApp;                      // Run App…
- (void)runWith:(SRRun *)run;           // the Run sheet, here if this window is in front of the person
@property(readonly) SRWatch *watch;
@property(readonly) NSWindow *window;
@end
NS_ASSUME_NONNULL_END
