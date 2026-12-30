// system.h — what iOS does to an app or for it, on demand (docs/system.md): the operations behind `skyroom openurl`,
// `background`, `push`… and the `system` object in scripts. Each file here adds its own with SRSystemOn.
#pragma once
#import "common.h"

@class JSValue;

// An operation's outcome, once, on any thread: its value (a property list, or nil) or what went wrong.
typedef void (^SRSystemReply)(id value, NSString *error);
typedef void (^SRSystemOperation)(NSDictionary *args, SRSystemReply reply);

void SRSystemOn(NSString *name, SRSystemOperation operation);   // runs on the main thread
void SRSystemPerform(NSString *name, NSDictionary *args, SRSystemReply reply);
SR_HIDDEN void SRInstallSystemBindings(JSValue *native);   // native.system(name, args, reply), for script/js/system.js

// What launches an app that isn't running, too: makes the BSAction its first scene gets, or says why there is none.
typedef void (^SRSystemMade)(id action, NSString *error);
SR_HIDDEN void SRSystemOnLaunch(NSString *name, void (^make)(NSDictionary *args, SRSystemMade made));
// The BSActions the app is launched with (`skyroom openurl` of an app that isn't running); waits for them to be made.
SR_HIDDEN NSSet *SRSystemLaunchActions(void);

// The app's own files and declarations.
SR_HIDDEN NSDictionary *SRAppEntitlements(void);
SR_HIDDEN NSString *SRStateFile(NSString *name);   // a file of SkyRoom's in the app's container (Library/SkyRoom)

// lifecycle.m: a script runs in the app, or no longer does. The app isn't suspended meanwhile.
void SRLifecycleScriptStarted(void);
SR_HIDDEN void SRLifecycleScriptEnded(void);
SR_HIDDEN void SRLifecycleEnding(void);       // the main thread has taken SkyRoom's request to end
SR_HIDDEN void SRLifecycleSceneMade(void);   // the app's first scene is being made, in front
SR_HIDDEN BOOL SRIsForeground(void);
// Moves the app to the foreground (or leaves it where it is) and has UIKit handle `action`.
SR_HIDDEN void SRDeliverAction(id action, BOOL foreground, dispatch_block_t done);

SR_HIDDEN void SRLifecycleStart(void);
SR_HIDDEN void SRLinksStart(void);
SR_HIDDEN NSArray<NSDictionary *> *SROpenedURLs(void);   // links.m: those the app has opened: { url, opened: whether anything took it }
SR_HIDDEN BOOL SRIsAssociated(NSString *service, NSString *host);   // links.m: com.apple.developer.associated-domains

// notifications.m: as the tcc module knows the permission for them
#define SR_NOTIFICATIONS_SERVICE "SkyRoomNotifications"
SR_HIDDEN void SRNotificationsStart(void);
SR_HIDDEN void SRPrivacyStart(void);
SR_HIDDEN void SRInstalledStart(void);
SR_HIDDEN void SRIconsStart(void);
SR_HIDDEN void SRLocationStart(void);
SR_HIDDEN void SRWidgetsStart(void);
SR_HIDDEN void SRIntentsStart(void);
SR_HIDDEN void SRTasksStart(void);
SR_HIDDEN void SRStoreStart(void);
SR_HIDDEN void SRiCloudStart(void);
SR_HIDDEN void SRMediaStart(void);
SR_HIDDEN void SRExtensionIntents(void);   // intents.m: in an extension of the app, once its libraries are loaded
SR_HIDDEN BOOL SRExtensionProgram(int argc, char *argv[]);   // widgets.m: runs the extension this process is; NO if it can't
SR_HIDDEN NSBundle *SRWidgetExtension(void);   // the app's, or nil
SR_HIDDEN NSString *SRExtensionHome(NSBundle *extension);    // its data container, made if need be
SR_HIDDEN int SRLocationAuthorization(void);   // location.m: CLAuthorizationStatus
SR_HIDDEN void SRAuthorizeLocation(int status);
SR_HIDDEN void SRLocationTellState(BOOL foreground);   // location.m: for locationd, which asks whether the app is in use
// conditions.m: `what` SkyRoom shows of the app has changed (protocol.h SR_MSG_CONDITIONS). Any thread.
SR_HIDDEN void SRConditionsTell(NSString *what, id value);
SR_HIDDEN void SRConditionsTellPrivacy(void);
SR_HIDDEN void SRViewServicesStart(void);
SR_HIDDEN void SRShareSheetStart(void);

// services.m: connects the app's XPC connections to a Mach service to an object `accept` sets on them (the exported
// object and the interfaces). Call as the module starts.
SR_HIDDEN void SRStandInFor(NSString *service, void (^accept)(NSXPCConnection *connection));
// A connection to the service itself, whatever stands in for it.
SR_HIDDEN NSXPCConnection *SRServiceConnection(NSString *service);

extern int gSRSystemVerbose;
#define SYSLOG(fmt, ...) fprintf(stderr, "[system] " fmt "\n", ##__VA_ARGS__)
#define SYSVLOG(fmt, ...) \
  do { \
    if (gSRSystemVerbose) { \
      SYSLOG(fmt, ##__VA_ARGS__); \
    } \
  } while (0)
