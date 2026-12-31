// springboard — the runtime's own SpringBoard, which the app starts the first time something needs it: an alert, a
// banner, the Home Screen (docs/springboard.md). client.m runs in the app, shell.m in SpringBoard.
#pragma once
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import "system/system.h"

// Whether iOS shows its own things over the app, for the user to answer (springboard=on, settings.h): permission alerts and
// banners. Else the app is answered at once and nothing is drawn.
SR_HIDDEN BOOL SRSpringBoardOn(void);
// Performs `operation` in SpringBoard, starting it first. The reply comes once, on any thread.
SR_HIDDEN void SRSpringBoardAsk(NSString *operation, NSDictionary *args, SRSystemReply reply);
// Starts a daemon of the runtime for this app alone, with none of its former records. Returns its pid, or -1.
SR_HIDDEN pid_t SRSpringBoardDaemon(NSString *label);
typedef enum { SRShownApp, SRShownHome, SRShownLock } SRShown;   // what is on the screen
SR_HIDDEN void SRSpringBoardShow(SRShown what, dispatch_block_t done);
SR_HIDDEN BOOL SRSpringBoardIsShown(void);   // not the app
SR_HIDDEN void SRSpringBoardSettings(NSDictionary<NSString *, NSString *> *changes);   // as SRSettingsChange takes them
// ActivityKit connects to liveactivitiesd the first time the app asks for its activities. liveactivitiesd turns down those of
// an app that can't be seen, and SpringBoard is who says that it can: waits until it has.
SR_HIDDEN void SRSpringBoardAwaitForActivities(void);
SR_HIDDEN void SRSpringBoardAsks(BOOL asks);   // the app asks the user something, or has the answer
SR_HIDDEN pid_t SRSpringBoardPID(void);   // 0: not started
SR_HIDDEN BOOL SRSpringBoardIsAt(CGPoint point);   // over the app there
SR_HIDDEN BOOL SRSpringBoardTransitioning(BOOL orDraws);   // an alert, a menu or the like comes or goes, or with `orDraws` the app's icon isn't drawn yet, or SpringBoard is too busy to say
SR_HIDDEN void SRSpringBoardTouch(int finger, int phase, float x, float y, BOOL own);   // !own: the app's, for its system gestures

// banners.m: the app's permission to send notifications, by the alert (`ask`) or without one, and a notification shown.
SR_HIDDEN void SRBannerAuthorize(UNAuthorizationOptions options, BOOL ask, void (^done)(BOOL granted));
SR_HIDDEN void SRBannerShow(UNNotificationRequest *request, NSSet<UNNotificationCategory *> *categories, UNAuthorizationOptions options);

// link.m: has the process at the other end of `peer` perform an operation, or performs one for it.
SR_HIDDEN void SRLinkAsk(xpc_connection_t peer, NSString *operation, NSDictionary *args, SRSystemReply reply);
SR_HIDDEN void SRLinkPerform(xpc_connection_t peer, xpc_object_t message);

// shell.m, in SpringBoard:
SR_HIDDEN void SRShellProcessStart(void);
SR_HIDDEN NSArray<UIWindow *> *SRShellAllWindows(void);
SR_HIDDEN NSArray<UIWindow *> *SRShellWindows(void);   // those of all its scenes that can be seen, back to front
SR_HIDDEN void SRShellReplace(NSString *class, NSString *selector, id block);
SR_HIDDEN void SRShellAround(NSString *class, NSString *selector, id (^make)(IMP original, SEL selector));
SR_HIDDEN NSString *SRShellAppID(void);
SR_HIDDEN void SRShellAskApp(NSString *operation, NSDictionary *args);
SR_HIDDEN void SRShellQuestion(NSDictionary *question, SRSystemReply reply);   // an alert: a CFUserNotification's keys, the response's number
SR_HIDDEN void SRHomeStart(void);   // home.m

// look.m: the app's own icon, and how the Home Screen looks.
SR_HIDDEN void SRLookServe(void);
SR_HIDDEN void SRLookChanged(NSDictionary<NSString *, NSString *> *settings);
SR_HIDDEN BOOL SRLookPending(void);   // the app's icon is gray, for iOS still draws it

// content.m: the processes that draw in SpringBoard's windows.
SR_HIDDEN extern NSString *const SRContentService;
SR_HIDDEN void SRContentServe(void);
SR_HIDDEN void SRContentTouch(NSDictionary *args);
SR_HIDDEN void SRContentElements(pid_t pid, uint32_t context, void (^found)(NSArray *));   // script/bindings.h; nil: it has no answer
SR_HIDDEN void SRContentProcessStart(void);   // in the process that draws there
