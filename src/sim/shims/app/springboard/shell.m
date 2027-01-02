// shell — in SpringBoard's process: does what the app asks of it, and keeps out of the app's way.
#import "springboard.h"
#import "hook.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include "hid/hid.h"
#include "script/bindings.h"
#include "script/script.h"
#include "settings/settings.h"
#include "spi.h"

@interface UIWindow (SRShell)
+ (NSArray<UIWindow *> *)allWindowsIncludingInternalWindows:(BOOL)internal onlyVisibleWindows:(BOOL)visible;
@end

void SRShellReplace(NSString *class, NSString *selector, id block) {
  Method m = SRMethod(NSClassFromString(class), NSSelectorFromString(selector), SRBlockTypes(block));
  if (m) {
    method_setImplementation(m, imp_implementationWithBlock(block));
  }
}

void SRShellAround(NSString *class, NSString *selector, id (^make)(IMP original, SEL selector)) {
  Class of = NSClassFromString(class);
  SEL named = NSSelectorFromString(selector);
  id block = make(class_getMethodImplementation(of, named), named);
  Method m = SRMethod(of, named, SRBlockTypes(block));
  if (m) {
    method_setImplementation(m, imp_implementationWithBlock(block));
  }
}

static BOOL gAskForNotifications;
static xpc_connection_t gApp;

NSArray<UIWindow *> *SRShellAllWindows(void) {
  return [UIWindow allWindowsIncludingInternalWindows:YES onlyVisibleWindows:NO];
}

NSArray<UIWindow *> *SRShellWindows(void) {
  NSMutableArray<UIWindow *> *windows = [[UIWindow allWindowsIncludingInternalWindows:YES onlyVisibleWindows:YES] mutableCopy];
  [windows filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(UIWindow *w, NSDictionary *bindings) {
    return w.windowScene && ![w isKindOfClass:NSClassFromString(@"UIRootSceneWindow")];
  }]];
  [windows sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
    double x = [[a.windowScene valueForKeyPath:@"_effectiveSettings.level"] doubleValue],
           y = [[b.windowScene valueForKeyPath:@"_effectiveSettings.level"] doubleValue];
    return [x == y ? @(a.windowLevel) : @(x) compare:x == y ? @(b.windowLevel) : @(y)];
  }];
  return windows;
}
@interface NSObject (SRBanners)
- (void)notificationTextInputView:(id)view didConfirmText:(NSString *)text forAction:(id)action;
- (void)_dismissPresentedBannerAnimated:(BOOL)animated reason:(NSString *)reason forceIfSticky:(BOOL)force;
@end
@interface NSObject (SRAlerts)
+ (instancetype)sharedInstance;
- (BOOL)hasVisibleAlert;
- (id)visibleAlertItem;
- (UIAlertController *)alertController;
@end
@interface NSObject (SRDisplayTraits)
+ (id)build:(void (^)(id settings))block;
@end
@interface NSObject (SRAppearance)
- (void)setModeValue:(NSInteger)value;
@end
@interface NSObject (SRLaunchServices)
+ (instancetype)defaultWorkspace;
- (instancetype)initWithLegacyRecordDictionary:(NSDictionary *)record;
- (id)registerContainerizedApplicationWithInstallationRecord:(id)app extensionInstallationRecords:(NSArray *)extensions
                                        personaUniqueStrings:(NSArray *)personas operationUUID:(NSUUID *)operation
                                              requestContext:(id)context saveObserver:(id)observer registrationError:(NSError **)error;
@end
static NSDictionary *Record(void) {
  return [NSDictionary dictionaryWithContentsOfFile:@(getenv("SKYROOM_SHELL_APP") ?: "")];
}
NSString *SRShellAppID(void) {
  static NSString *app;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    app = Record()[@"CFBundleIdentifier"];
  });
  return app;
}
static void Register(NSDictionary *record) {
  NSMutableArray *extensions = [NSMutableArray array];
  for (NSDictionary *extension in [record[@"_LSBundlePlugins"] allValues]) {
    [extensions addObject:[[NSClassFromString(@"ICLAppExtensionRecord") alloc] initWithLegacyRecordDictionary:extension]];
  }
  NSError *error = nil;
  id app = [[NSClassFromString(@"ICLAppRecord") alloc] initWithLegacyRecordDictionary:record];
  id token = [[NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace]
      registerContainerizedApplicationWithInstallationRecord:app extensionInstallationRecords:extensions personaUniqueStrings:nil
      operationUUID:NSUUID.UUID requestContext:nil saveObserver:nil registrationError:&error];
  if (!token) {
    SYSLOG("LaunchServices doesn't take the app: %s", error.description.UTF8String);
  }
}

// The mode of the whole device: SpringBoard hands it to the widgets too.
static void ApplyAppearance(void) {
  static id mode;
  mode = mode ?: [[NSClassFromString(@"UISUserInterfaceStyleMode") alloc] init];
  [mode setModeValue:[SRSetting(@"appearance") isEqualToString:@"dark"] ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight];
}

// iOS 27.3: UIKit finds the display for a CADisplayLink, and so for a long press, by a name that SpringBoard gives it. The
// display is the app's.
static NSSet<NSString *> *gDisplayNames;
static void NameDisplay(void) {
  if (gApp && gDisplayNames) {
    SRShellAskApp(@"display-names", @{ @"names": gDisplayNames.allObjects });
  }
}

static void Serve(void) {
  dispatch_queue_t ready = dispatch_queue_create_with_target("com.tabonx.skyroom.springboard", DISPATCH_QUEUE_SERIAL, dispatch_get_main_queue());
  dispatch_suspend(ready);
  xpc_connection_t listener = xpc_connection_create(NULL, ready);
  xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
    if (xpc_get_type(peer) != XPC_TYPE_CONNECTION) {
      return;
    }
    xpc_connection_set_target_queue(peer, ready);
    xpc_connection_set_event_handler(peer, ^(xpc_object_t message) {
      if (xpc_get_type(message) == XPC_TYPE_DICTIONARY) {
        SRLinkPerform(peer, message);
      }
    });
    gApp = peer;
    xpc_connection_activate(peer);
    NameDisplay();
  });
  xpc_connection_activate(listener);
  SRHelperCheckIn(listener);
  [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    dispatch_async(dispatch_get_main_queue(), ^{
      ApplyAppearance();
      SRHomeStart();
      SRLookChanged(SRSettings());
      dispatch_resume(ready);
    });
  }];
}

void SRShellAskApp(NSString *operation, NSDictionary *args) {
  SRLinkAsk(gApp, operation, args, ^(id value, NSString *error) {
    if (error) {
      SYSLOG("the app doesn't take %s: %s", operation.UTF8String, error.UTF8String);
    }
  });
}

static void Respond(UNNotificationResponse *response, void (^done)(BOOL)) {
  NSDictionary *actions = @{ UNNotificationDefaultActionIdentifier: @"", UNNotificationDismissActionIdentifier: @"dismiss" };
  NSString *action = actions[response.actionIdentifier] ?: response.actionIdentifier;
  NSMutableDictionary *args = [@{ @"id": response.notification.request.identifier } mutableCopy];
  args[@"action"] = action.length ? action : nil;
  args[@"text"] = [response isKindOfClass:UNTextInputNotificationResponse.class] ? ((UNTextInputNotificationResponse *)response).userText : nil;
  SRLinkAsk(gApp, @"notifications-tap", args, ^(id value, NSString *error) {
    if (error) {
      SYSLOG("the app doesn't take the response: %s", error.UTF8String);
    }
    done(!error);
  });
}

static void WaitForAlert(double seconds, SRSystemReply reply) {
  UIAlertController *alert = [[[NSClassFromString(@"SBAlertItemsController") sharedInstance] visibleAlertItem] alertController];
  if (seconds <= 0 || (alert.viewIfLoaded.window && !alert.isBeingPresented)) {
    reply(nil, nil);
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    WaitForAlert(seconds - 0.02, reply);
  });
}

extern CFTypeRef UserNotificationCreate(CFAllocatorRef a, CFTimeInterval timeout, CFOptionFlags flags, SInt32 *error, CFDictionaryRef d) __asm__("_CFUserNotificationCreate");
extern SInt32 UserNotificationReceiveResponse(CFTypeRef question, CFTimeInterval timeout, CFOptionFlags *response) __asm__("_CFUserNotificationReceiveResponse");

void SRShellQuestion(NSDictionary *question, SRSystemReply reply) {
  NSMutableDictionary *text = [question mutableCopy];
  text[@"SBUserNotificationAllowedApplications"] = nil;   // it would wait until it has one of them in front
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    CFTypeRef question = UserNotificationCreate(NULL, 0, 0, NULL, (__bridge CFDictionaryRef)text);
    CFOptionFlags response = 0;
    if (!question || UserNotificationReceiveResponse(question, 0, &response)) {
      reply(nil, @"SpringBoard showed no alert");
    } else {
      reply(@(response & 3), nil);
    }
    if (question) {
      CFRelease(question);
    }
  });
}

void SRShellProcessStart(void) {
  // What SpringBoard starts again and again, since it never comes up here.
  if (@available(iOS 27, *)) {
    SRShellReplace(@"_UIKeyboardArbiterHostInputUISceneImpl", @"sceneWillDeactivate:withContext:", ^(id self, id scene, id context) {});
  }
  SRShellReplace(@"SBFSceneWorkspaceDefaultDelegate", @"sceneDidDeactivate:withContext:", ^(id self, id scene, id context) {});
  SRShellReplace(@"HKSPXPCConnectionProvider", @"_retryPendingMessages", ^(id self) {});
  // The app forgets its former permission before it asks, as its own record says.
  SRShellReplace(@"NSXPCConnection", @"uns_isInternalUserNotificationsTool", ^BOOL(id self) {
    return YES;
  });
  // Before each banner linkd of iOS 27.2 waits 5 s for SpringBoard's App Intents, and there are none.
  SRReplace(object_getClass(NSXPCConnection.class), NSSelectorFromString(@"ln_applicationServiceWithError:"), ^id(id self, NSError **error) {
    if (error) {
      *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSXPCConnectionInvalid userInfo:nil];
    }
    return nil;
  });
  SRShellReplace(@"SBHomeGrabberView", @"_calculatePresence", ^NSInteger(id self) {
    return 2;   // hidden, as it soon is over an app
  });
  if (NSClassFromString(@"SBSceneRenderingEnviromentManagerDefaultBKSInterface")) {
    SRShellReplace(@"SBSceneRenderingEnviromentManagerDefaultBKSInterface", @"setDisplayIdentifiers:forDisplayUUID:", ^(id self, NSSet *names, NSString *display) {
      gDisplayNames = [names copy];
      dispatch_async(dispatch_get_main_queue(), ^{
        NameDisplay();
      });
    });
  }
  // It is on the cover of a phone that folds, and FrontBoard makes no configuration of the display inside.
  SRForward(object_getClass(NSClassFromString(@"CADisplay")), NSSelectorFromString(@"displays"), all, NSArray *(*)(Class, SEL), ^NSArray *(Class self) {
    NSArray *displays = all(self, NSSelectorFromString(@"displays"));
    return displays.count ? @[ displays.firstObject ] : displays;
  });
  Class traits = NSClassFromString(@"BKSDisplayTraits");
  if (traits) {   // iOS 27.3: without them the display shows no content, and nothing on it is accessible
    SRShellReplace(@"BKSDisplayService", @"traitsForDisplayUUID:", ^id(id self, NSString *display) {
      return [traits build:^(id settings) {}];   // an ordinary display's, as the Simulator says
    });
  }
  SRSystemOn(@"ready", ^(NSDictionary *args, SRSystemReply reply) {
    reply(@{ @"pid": @(getpid()), @"alert": @([[NSClassFromString(@"SBAlertItemsController") sharedInstance] hasVisibleAlert]) }, nil);
  });
  SRSystemOn(@"alert", ^(NSDictionary *args, SRSystemReply reply) {
    WaitForAlert(5, reply);
  });
  SRSystemOn(@"transitioning", ^(NSDictionary *args, SRSystemReply reply) {
    reply(@(SRTransitioning() || ([args[@"orDraws"] boolValue] && SRLookPending())), nil);
  });
  SRSystemOn(@"question", ^(NSDictionary *args, SRSystemReply reply) {
    SRShellQuestion(args, reply);
  });
  SRSystemOn(@"settings", ^(NSDictionary *args, SRSystemReply reply) {
    reply(nil, SRSettingsChange(args));
    ApplyAppearance();
    SRLookChanged(args);
  });
  SRSystemOn(@"touch", ^(NSDictionary *args, SRSystemReply reply) {
    SRContentTouch(args);
    reply(nil, nil);
  });
  SRSystemOn(@"eval", ^(NSDictionary *args, SRSystemReply reply) {
    SRScriptRun(args[@"source"], reply);
  });
  SRSystemOn(@"notifications", ^(NSDictionary *args, SRSystemReply reply) {
    gAskForNotifications = [args[@"ask"] boolValue];
    reply(nil, nil);
  });
  SRShellAround(@"UNSAuthorizationAlertController", @"requestAuthorizationForBundleIdentifier:displayName:usageDescription:withResult:", ^id(IMP original, SEL selector) {
    return ^(id self, NSString *app, NSString *name, NSString *usage, id result) {
      if (gAskForNotifications) {
        ((void (*)(id, SEL, id, id, id, id))original)(self, selector, app, name, usage, result);
      } else {
        ((void (^)(NSInteger))result)(1);
      }
    };
  });
  // Launches the app with the user's response, which runs and gets it here.
  SRShellReplace(@"UNSApplicationLauncher", @"foregroundLaunchApplication:withResponse:launchImageName:origin:endpoint:completionHandler:",
          ^(id self, NSString *app, UNNotificationResponse *response, id image, id origin, id endpoint, void (^done)(BOOL)) {
    Respond(response, done);
    dispatch_async(dispatch_get_main_queue(), ^{   // as the app's opening does
      [[UIApplication.sharedApplication valueForKeyPath:@"notificationDispatcher.bannerDestination"] _dismissPresentedBannerAnimated:YES reason:@"open" forceIfSticky:YES];
    });
  });
  SRShellReplace(@"UNSApplicationLauncher", @"backgroundLaunchApplication:withResponse:completionHandler:", ^(id self, NSString *app, UNNotificationResponse *response, void (^done)(BOOL)) {
    Respond(response, done);
  });
  // "Send" waits for the keyboard to accept its correction, and there is none.
  SRShellReplace(@"NCNotificationTextInputView", @"_buttonPressed:", ^(id self, id sender) {
    UITextView *field = [self valueForKey:@"textView"];
    [[self valueForKey:@"delegate"] notificationTextInputView:self didConfirmText:field.text forAction:[self valueForKey:@"action"]];
    field.text = nil;
  });
  Register(Record());
  if (Record()[@"TestRunner"]) {
    Register(Record()[@"TestRunner"]);
  }
  SRLookServe();
  SRContentServe();
  Serve();
}
