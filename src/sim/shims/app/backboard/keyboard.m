// keyboard.m — what UIKit hears from backboardd, SpringBoard and assistantd before it lets one type (docs/hid.md).
#import <UIKit/UIKit.h>
#import "app.h"
#import "backboard.h"
#import "hook.h"
#include "hid/hid.h"
#include "settings/settings.h"

static BOOL gVerbose;
#define LOG(fmt, ...) fprintf(stderr, "[hid] " fmt "\n", ##__VA_ARGS__)
#define VLOG(fmt, ...) \
  do { \
    if (gVerbose) { \
      LOG(fmt, ##__VA_ARGS__); \
    } \
  } while (0)

// ---------------------------------------------------------------- hardware keyboard availability
// UIKit decides "hardware keyboard attached" (=> no software keyboard, UIKeyboardImpl in hardware-keyboard mode) from
// GSEventIsHardwareKeyboardAttached(), which reads notifyd state that backboardd sets (GSEventSetHardwareKeyboardAttached).
// There is no notifyd/backboardd here, so interpose it (cross-image call from UIKitCore). Default: attached, since the
// host Mac keyboard is the input device; not with keyboard=software (settings/), when the on-screen one shows.
extern Boolean GSEventIsHardwareKeyboardAttached(void);
static Boolean my_GSEventIsHardwareKeyboardAttached(void) {
  return SRModuleOn(SRModuleHID) ? ![SRSetting(@"keyboard") isEqualToString:@"software"] : GSEventIsHardwareKeyboardAttached();
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  void *n, *o;
} interposers[] = {
  { (void *)my_GSEventIsHardwareKeyboardAttached, (void *)GSEventIsHardwareKeyboardAttached },
};

// ---------------------------------------------------------------- keyboard focus (event-deferring chain)
// UIKit only attaches the keyboard (UIKeyboardImpl delegate = first responder) once the scene "has keyboard focus":
// _UIKeyboardFocusAssistant asks a BKSHIDEventDeliveryPolicyObserver whether the scene's deferring token
// (FBSScene.ui_eventDeferringToken) is the final target of the keyboardFocus deferring chain. backboardd computes
// those chains and pushes them over the hid-services BSService (BKHIDEventDeliveryObserver) by calling the client
// method -[BKSHIDEventObserver didUpdateDeferringChains:withReply:]. We are backboardd here: call it in-process with
// one chain per environment (keyboardFocus, system) on the builtin display: [this pid / scene token], end of chain.
@interface NSObject (SRDeferring)
+ (id)sharedInstance;
+ (id)keyboardFocusEnvironment;
+ (id)systemEnvironment;
+ (id)builtinDisplay;
- (id)initWithDisplay:(id)d environment:(id)e;
- (id)initWithPID:(int)pid token:(id)t;
- (id)initWithIdentity:(id)i compatibilityDisplay:(id)cd selectionPath:(id)sp path:(NSArray *)p modalities:(id)m constraints:(id)c
        containsSubset:(BOOL)sub containsEndOfChain:(BOOL)end finalStringTargetIndex:(long long)idx generation:(unsigned long long)gen;
- (void)didUpdateDeferringChains:(NSArray *)chains withReply:(id)reply;
- (id)_initWithPID:(int)pid token:(id)t;
- (id)initWithIdentity:(id)i compatibilityDisplay:(id)cd path:(NSArray *)p;
- (void)didUpdateDeferringChains:(NSArray *)chains;
+ (id)build:(void (^)(id))f;
- (void)didUpdateDeferringObservations:(NSSet *)observations;   // before iOS 27, which finds them in the chains
- (id)_FBSScene;
- (id)ui_eventDeferringToken;
- (id)identityToken;
- (NSString *)stringRepresentation;
+ (id)tokenForString:(NSString *)s;
@end
#define SR_POLICY_TARGET 2   // -policyStatus of the last in a chain; 1 is an ancestor
static unsigned long long gChainGeneration = 1;
static id gLastFocusToken;
static void SRPushDeferringChains(void) {
  UIWindowScene *ws = SRHIDScene();
  id fbs = [ws _FBSScene];
  id token;
  if ([fbs respondsToSelector:@selector(ui_eventDeferringToken)]) {
    token = [fbs ui_eventDeferringToken];
  } else {   // UIKit uses this same token (its scene identity token's string)
    NSString *str = [[fbs identityToken] stringRepresentation];
    token = str ? [NSClassFromString(@"BKSHIDEventDeferringToken") tokenForString:str] : nil;
  }
  if (!token) {
    VLOG("no scene deferring token yet");
    return;
  }
  if ([token isEqual:gLastFocusToken]) {
    return;
  }
  gLastFocusToken = token;
  id disp = [NSClassFromString(@"BKSHIDEventDisplay") builtinDisplay];
  Class EnvC = NSClassFromString(@"BKSHIDEventDeferringEnvironment");
  NSMutableArray *chains = [NSMutableArray array];
  for (id env in @[[EnvC keyboardFocusEnvironment], [EnvC systemEnvironment]]) {
    id ident = [[NSClassFromString(@"BKSEventDeferringChainIdentity") alloc] initWithDisplay:disp environment:env];
    id target = [NSClassFromString(@"BKSHIDEventDeferringTarget") alloc];
    target = [target respondsToSelector:@selector(initWithPID:token:)] ? [target initWithPID:getpid() token:token] : [target _initWithPID:getpid() token:token];
    id chain = [NSClassFromString(@"BKSHIDEventDeliveryChain") alloc];
    SEL full = @selector(initWithIdentity:compatibilityDisplay:selectionPath:path:modalities:constraints:containsSubset:containsEndOfChain:finalStringTargetIndex:generation:);
    if ([chain respondsToSelector:full]) {
      chain = [chain initWithIdentity:ident compatibilityDisplay:nil selectionPath:nil path:@[target] modalities:nil constraints:nil
                       containsSubset:NO containsEndOfChain:YES finalStringTargetIndex:0 generation:gChainGeneration++];
    } else {
      chain = [chain initWithIdentity:ident compatibilityDisplay:nil path:@[target]];
    }
    if (chain) {
      [chains addObject:chain];
    }
  }
  VLOG("keyboard focus: deferring chains -> scene token %s", [[token description] UTF8String]);
  id observer = [NSClassFromString(@"BKSHIDEventObserver") sharedInstance];
  if ([observer respondsToSelector:@selector(didUpdateDeferringChains:withReply:)]) {
    [observer didUpdateDeferringChains:chains withReply:nil];
  } else {
    [observer didUpdateDeferringChains:chains];   // before iOS 27
  }
  if ([observer respondsToSelector:@selector(didUpdateDeferringObservations:)]) {
    id observation = [NSClassFromString(@"BKSHIDEventPolicyObservation") build:^(NSObject *o) {
      [o setValuesForKeysWithDictionary:@{ @"pid": @(getpid()), @"display": disp, @"environment": [EnvC keyboardFocusEnvironment], @"token": token,
                                           @"policyStatus": @(SR_POLICY_TARGET), @"finalStringToken": @YES }];
    }];
    [observer didUpdateDeferringObservations:[NSSet setWithObject:observation]];
  }
}

// ---------------------------------------------------------------- dictation without a network
// Without a network, dictation is there if its models are, which assistantd says. No assistantd runs: each question fails,
// AFDictationConnection reports a change, and the keyboard's dock asks again, so that the main thread does nothing else.
static BOOL sr_offlineDictation(id self, SEL _cmd, NSString *language, BOOL synchronous) {
  return NO;
}
static id (*orig_dictationConnection)(id, SEL);
static id sr_dictationConnection(id self, SEL _cmd) {   // UIKit loads AssistantServices here
  id connection = orig_dictationConnection(self, _cmd);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    Method m = SRMethod([connection class], NSSelectorFromString(@"forcedOfflineDictationIsAvailableForLanguage:synchronous:"), "B@:@B");
    if (m) {
      method_setImplementation(m, (IMP)sr_offlineDictation);
    }
  });
  return connection;
}
static void SRNoOfflineDictation(void) {
  Method m = SRMethod(NSClassFromString(@"UIDictationConnection"), NSSelectorFromString(@"connection"), "@@:");
  if (m) {
    orig_dictationConnection = (void *)method_setImplementation(m, (IMP)sr_dictationConnection);
  }
}

// ---------------------------------------------------------------- remote keyboard arbiter
// _UIRemoteKeyboards is the client of SpringBoard's keyboard arbiter (com.apple.UIKit.KeyboardManagement.hosted).
// Without SpringBoard its connection fails and -queue_failedConnection: "hands the keyboard away" (a keyboard-down
// change, isLocalEvent) => the focused text field immediately resigns first responder (and it retries every 10 s).
// Swallow the failure: the arbiter proxy stays unusable (calls fail softly), the keyboard stays with this process.
// (Turning +[_UIRemoteKeyboards enabled] off instead makes UIKit host the keyboard in a local FrontBoard scene, which
// asserts in FBWorkspaceEventDispatcher.) HID_KEEP_REMOTE_KEYBOARDS=1 disables this.
static id sr_none(id self, SEL _cmd, ...) { return nil; }
static void SRNeutralizeRemoteKeyboards(void) {
  for (NSString *name in @[ @"queue_failedConnection:", @"proxy" ]) {
    Method m = SRMethod(NSClassFromString(@"_UIRemoteKeyboards"), NSSelectorFromString(name), "@@:");
    if (m) {
      method_setImplementation(m, (IMP)sr_none);
    }
  }
}


void SRBackBoardKeyboardStart(void) {
  gVerbose = getenv("HID_VERBOSE") != NULL;
  SRNoOfflineDictation();
  if (!getenv("HID_KEEP_REMOTE_KEYBOARDS")) {
    SRNeutralizeRemoteKeyboards();
  }
  if (!getenv("HID_NO_FOCUS")) {
    for (NSNotificationName n in @[UISceneDidActivateNotification, UIWindowDidBecomeKeyNotification]) {
      [[NSNotificationCenter defaultCenter] addObserverForName:n object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        SRPushDeferringChains();
      }];
    }
  }
}
