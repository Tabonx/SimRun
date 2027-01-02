// scenes — app.dylib's in-process "FrontBoard host" for iOS-Simulator UIKit apps run as plain host processes.
//
// No Mach services are needed.
//
// How it works (see docs/scenes.md):
//  * UIKit's _UIApplicationMainPreparations calls FBSWorkspaceInitialize(options{delegate=UIApp}) (cross-image ->
//    interposable). We call the original, then register an extra "scenes source" with the FBSWorkspace: a
//    FBSWorkspaceScenesClient whose BSServiceConnection is a local fake (SRFakeConnection). Its remoteTarget is
//    SRFakeHost, an in-process implementation of <FBSWorkspaceServiceClientInterface> (what SpringBoard/FrontBoard
//    would implement).
//  * We then invoke, on the workspace queue, the same <FBSWorkspaceServiceServerInterface> method SpringBoard would
//    send over XPC: -[FBSWorkspaceScenesClient createSceneWithIdentity:parameters:transitionContext:completion:].
//    FrontBoardServices builds the FBSScene, calls UIApplicationSceneClientAgent -> -[UIApplication
//    workspace:didCreateScene:...] -> UIWindowScene + scene delegate -scene:willConnectToSession:options:.
//  * Later settings changes (resize, foreground/background, orientation) go through
//    -[FBSWorkspaceScenesClient sceneID:updateWithSettingsDiff:transitionContext:completion:] (SRScenesUpdate()).
//
// What backboardd would do is in backboard/.
// Exported API (scenes.h): SRScenesUpdate, SRScenesSend, SRScenesTerminate, SRScenesSetLayersCallback, SRScenesGetMainContextID.
// Env: SCENES_W/SCENES_H/SCENES_SCALE (default: the display, SIMULATOR_MAINSCREEN_*), SCENES_VERBOSE, SCENES_NO_SINK.
#import <Foundation/Foundation.h>
#import "hook.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "app.h"
#include "backboard/backboard.h"
#include "scenes.h"
#include "shell.h"
#include "settings/settings.h"
#import "system/system.h"

#define LOG(fmt, ...) fprintf(stderr, "[scenes] " fmt "\n", ##__VA_ARGS__)
static BOOL gVerbose;
#define VLOG(fmt, ...) \
  do { \
    if (gVerbose) { \
      LOG(fmt, ##__VA_ARGS__); \
    } \
  } while (0)

// ---------------------------------------------------------------- private API declarations
@interface NSObject (SRPrivate)
// FBSWorkspace / BSServiceQueue
- (void)performAsync:(dispatch_block_t)b;
- (void)performAsyncAndWait:(dispatch_block_t)b;
// FBSWorkspaceScenesClient
- (void)_registerSource:(id)source;
- (id)delegate;
+ (id)nullEndpointForService:(NSString *)service instance:(NSString *)instance;
+ (NSString *)identifier;
- (void)handshakeWithRemnants:(id)r;
- (void)createSceneWithIdentity:(id)identity parameters:(id)params transitionContext:(id)tc completion:(void (^)(id))c;
- (void)sceneID:(id)sceneIdentity updateWithSettingsDiff:(id)diff transitionContext:(id)tc completion:(void (^)(id))c;
- (void)willTerminateWithTransitionContext:(id)tc;
// FBSSceneTransitionContext, UIApplicationSceneTransitionContext
- (void)setActions:(NSSet *)actions;
- (void)setPayload:(NSDictionary *)payload;
- (id)workspaceOriginatingProcess;   // UISOpenURLAction
// FBSSceneIdentity / parameters / settings
+ (id)identityForIdentifier:(NSString *)i workspaceIdentifier:(NSString *)w;
+ (id)parametersForSpecification:(id)spec;
+ (id)specification;
- (void)updateSettingsWithBlock:(void (^)(id))b;
- (void)setDisplay:(id)displayConfiguration;
- (id)settings;
- (id)mutableCopy;
+ (id)diffFromSettings:(id)a toSettings:(id)b;
- (id)displayConfiguration;
- (id)sceneWithIdentity:(id)identity;
- (id)clientSettings;
- (id)layers;
- (NSSet *)actions;
- (UIInterfaceOrientationMask)requestedInterfaceOrientationMask;
- (BOOL)canSendResponse;
- (void)sendResponse:(id)response;
+ (id)response;
- (uint32_t)contextID;
- (UIInterfaceOrientation)interfaceOrientation;
- (UIInterfaceOrientationMask)supportedInterfaceOrientations;
- (BOOL)statusBarHidden;
- (id)initWithTargetOrientation:(UIInterfaceOrientation)target currentOrientation:(UIInterfaceOrientation)current;
- (UIInterfaceOrientation)interfaceOrientationForSupportedOrientations:(UIInterfaceOrientationMask)mask preferredOrientation:(UIInterfaceOrientation)preferred;
// FBSDisplayConfigurationBuilder, FBSDisplayMode
- (id)initWithConfiguration:(id)configuration;
- (void)setUniqueIdentifier:(NSString *)identifier;
- (void)setUIKitMainLike;
- (id)currentMode;
- (id)_copyWithOverrideSize:(CGSize)size;
- (void)setCurrentMode:(id)mode preferredMode:(id)preferred otherModes:(NSArray *)others;
- (void)setPixelSize:(CGSize)size nativeBounds:(CGRect)nativeBounds bounds:(CGRect)bounds;
- (id)buildConfigurationWithError:(NSError **)error;
@end
// UIMutableApplicationSceneSettings / FBSMutableSceneSettings setters
@protocol SRMutableSceneSettings
- (void)setFrame:(CGRect)f;
- (void)setLevel:(double)l;
- (void)setInterfaceOrientation:(long long)o;
- (void)setForeground:(BOOL)f;
- (void)setDeactivationReasons:(unsigned long long)r;
- (void)setDeviceOrientation:(long long)o;
- (void)setInterfaceOrientationMode:(long long)m;
- (void)setInterfaceOrientationMapResolver:(id)r;
- (void)setUserInterfaceStyle:(long long)s;
- (void)setAccessibilityContrast:(long long)c;
- (void)setCanShowAlerts:(BOOL)b;
- (void)setPersistenceIdentifier:(NSString *)p;
- (void)setDisplayConfiguration:(id)c;
@end

static BOOL SRSetIvarIfPresent(id obj, const char *name, id value);
static void SRWorkspaceAsync(dispatch_block_t block);

#define SR_ORIENTATION_MODE_DYNAMIC 1     // the app says which orientations its view controllers support
#define SR_ORIENTATION_MODE_ALWAYS_ALL 2   // it turns with the device, whatever they support

// ---------------------------------------------------------------- config
static CGFloat gW = 402, gH = 874, gScale = 3;
CGSize SRScenesSize(void) {
  return CGSizeMake(gW, gH);
}
CGFloat SRScenesScale(void) {
  return gScale;
}
CGSize SRScenesInnerSize(void) {
  const char *w = getenv("SKYROOM_INNER_WIDTH"), *h = getenv("SKYROOM_INNER_HEIGHT");
  return w && h ? CGSizeMake(atof(w) / gScale, atof(h) / gScale) : CGSizeZero;
}
UIScreen *SRScenesScreen(void) {
  for (UIScene *scene in SRScenesInnerSize().width ? UIApplication.sharedApplication.connectedScenes : nil) {
    if ([scene isKindOfClass:UIWindowScene.class]) {
      return ((UIWindowScene *)scene).screen;
    }
  }
  return UIScreen.mainScreen;
}
static NSString *gSceneID;
static id gWorkspace, gScenesClient, gHost, gConn, gIdentity;
static id gCurrentSettings; // last settings we sent (immutable FBSSceneSettings subclass)
static UIInterfaceOrientation gOrientation = UIInterfaceOrientationPortrait;   // the scene's; workspace queue
static SRPosture gPosture = SRPostureClosed;                                    // the same
static BOOL gInside, gArrived = YES;                                            // on the screen inside a phone that folds; no longer moving
static id gCover, gInner;                                                       // FBSDisplayConfiguration

// ---------------------------------------------------------------- fake host (<FBSWorkspaceServiceClientInterface>)
static void SRCallBlockWithNils(id blk) {
  if (!blk) {
    return;
  }
  ((void (^)(id, id))blk)(nil, nil); // completion blocks here take (error) or (response, error); extra nil is harmless
}

// Integrator API: get told which CAContext IDs the scene wants displayed (FBSSceneClientSettings.layers), i.e. what a
// host would wrap in CALayerHost(contextId). Called on the FBS workspace queue whenever the client settings change.
static SRScenesLayersCallback gLayersCB;
static void *gLayersCtx;
__attribute__((visibility("default"))) void SRScenesSetLayersCallback(SRScenesLayersCallback cb, void *ctx) {
  gLayersCB = cb;
  gLayersCtx = ctx;
}
static uint32_t gMainContextID;
__attribute__((visibility("default"))) uint32_t SRScenesGetMainContextID(void) {
  return gMainContextID;
}

static void (^gClientSettingsHandler)(id, long);
void SRScenesSetClientSettingsHandler(void (^handler)(id, long)) {
  gClientSettingsHandler = [handler copy];
}

// ---------------------------------------------------------------- orientation
static id SRClientSettings(void) {
  return [[gScenesClient sceneWithIdentity:gIdentity] clientSettings];
}

static BOOL gStatusBarHidden;   // by the app; workspace queue
static UIInterfaceOrientation gRequested;   // by the app, until the device is turned; workspace queue

// How the device is held for each UIInterfaceOrientation. A device turned to the left has its home indicator on the
// right: the interface is "landscape right".
static NSArray<NSString *> *SRTurns(void) {
  return @[ @"", @"portrait", @"portrait-upside-down", @"landscape-left", @"landscape-right" ];
}

static UIInterfaceOrientation SRDeviceOrientation(void) {
  if (gRequested && !gInside) {
    return gRequested;
  }
  return (UIInterfaceOrientation)[SRTurns() indexOfObject:SRSetting(@"orientation") ?: SRTurns()[1]];
}

static UIInterfaceOrientationMask SRInfoPlistOrientations(void) {
  NSDictionary *info = NSBundle.mainBundle.infoDictionary;
  BOOL pad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
  NSArray *names = info[pad ? @"UISupportedInterfaceOrientations~ipad" : @"UISupportedInterfaceOrientations~iphone"]
      ?: info[@"UISupportedInterfaceOrientations"];
  NSDictionary *orientations = @{ @"UIInterfaceOrientationPortrait": @(UIInterfaceOrientationPortrait),
                                  @"UIInterfaceOrientationPortraitUpsideDown": @(UIInterfaceOrientationPortraitUpsideDown),
                                  @"UIInterfaceOrientationLandscapeLeft": @(UIInterfaceOrientationLandscapeLeft),
                                  @"UIInterfaceOrientationLandscapeRight": @(UIInterfaceOrientationLandscapeRight) };
  UIInterfaceOrientationMask mask = 0;
  for (NSString *name in names) {
    mask |= orientations[name] ? 1 << [orientations[name] integerValue] : 0;
  }
  return mask;
}

static UIInterfaceOrientation SRResolve(UIInterfaceOrientationMask mask, UIInterfaceOrientation preferred) {
  return [[[NSClassFromString(@"BSCanonicalOrientationMapResolver") alloc] initWithTargetOrientation:SRDeviceOrientation() currentOrientation:gOrientation]
      interfaceOrientationForSupportedOrientations:mask preferredOrientation:preferred];
}

// The device's orientation if the app supports it, else what SpringBoard's own resolver picks. Until the app's view
// controllers have said what they support, its Info.plist counts.
static UIInterfaceOrientation SRResolveOrientation(void) {
  if (gInside) {   // the screen inside is a quarter turn from the cover, and every app turns on it
    static const UIInterfaceOrientation inside[] = {
      [UIInterfaceOrientationPortrait] = UIInterfaceOrientationLandscapeLeft,
      [UIInterfaceOrientationPortraitUpsideDown] = UIInterfaceOrientationLandscapeRight,
      [UIInterfaceOrientationLandscapeRight] = UIInterfaceOrientationPortrait,
      [UIInterfaceOrientationLandscapeLeft] = UIInterfaceOrientationPortraitUpsideDown,
    };
    return inside[SRDeviceOrientation()];
  }
  id client = SRClientSettings();
  BOOL known = [client respondsToSelector:@selector(supportedInterfaceOrientations)] && [client supportedInterfaceOrientations];
  UIInterfaceOrientationMask mask = known ? [client supportedInterfaceOrientations] : SRInfoPlistOrientations();
  if (!NSClassFromString(@"BSCanonicalOrientationMapResolver") || !mask) {
    return SRDeviceOrientation();
  }
  return SRResolve(mask, known ? [client interfaceOrientation] : UIInterfaceOrientationUnknown);
}

// -[UIWindowScene requestGeometryUpdateWithPreferences:errorHandler:], which has checked that the app supports them.
static void SRAnswerOrientationRequests(id transitionContext) {
  Class request = NSClassFromString(@"_UIOrientationRequestAction");
  for (id action in [transitionContext actions]) {
    if (![action isKindOfClass:request]) {
      continue;
    }
    UIInterfaceOrientation orientation = SRResolve([action requestedInterfaceOrientationMask], UIInterfaceOrientationUnknown);
    gRequested = orientation;
    SRScenesUpdate(gW, gH);
    if ([action canSendResponse]) {
      [action sendResponse:[NSClassFromString(@"BSActionResponse") response]];
    }
  }
}

static NSString *gStays;   // main queue
NSString *SRScenesStays(void) {
  return gStays;
}

static void SRReportStays(NSString *stays) {
  if ([stays isEqualToString:gStays]) {
    return;
  }
  gStays = stays = stays.mutableCopy;   // a later one with the same words is another
  // An app can turn itself once it has seen the device turn.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, stays.length ? NSEC_PER_SEC : 0), dispatch_get_main_queue(), ^{
    if (gStays == stays) {
      SRConditionsTell(@"stays", stays);
    }
  });
}

static void SRReportClientSettings(id clientSettings) {
  UIInterfaceOrientation orientation = gOrientation;
  BOOL inside = gInside;
  BOOL known = [clientSettings respondsToSelector:@selector(supportedInterfaceOrientations)] && [clientSettings supportedInterfaceOrientations];
  NSString *stays = known && !inside && !gRequested && orientation != SRDeviceOrientation() ? SRTurns()[(NSUInteger)orientation] : @"";
  dispatch_async(dispatch_get_main_queue(), ^{
    SRReportStays(stays);
    SRRenderSetScreen(inside, orientation);
    if (clientSettings && gClientSettingsHandler) {
      gClientSettingsHandler(clientSettings, orientation);
    }
  });
}

static void SRReportLayers(void) {
  id cs = SRClientSettings();
  BOOL hidden = [cs respondsToSelector:@selector(statusBarHidden)] && [cs statusBarHidden];
  if (SRResolveOrientation() != gOrientation || hidden != gStatusBarHidden) {
    gStatusBarHidden = hidden;
    SRScenesUpdate(gW, gH);
  }
  SRReportClientSettings(cs);
  id layers = [cs respondsToSelector:@selector(layers)] ? ((id (*)(id, SEL))objc_msgSend)(cs, @selector(layers)) : nil; // NSOrderedSet<FBSSceneLayer *>
  uint32_t ids[16];
  double lv[16];
  size_t n = 0;
  for (id l in layers) {
    if (n == 16) {
      break;
    }
    if ([l respondsToSelector:@selector(contextID)]) {
      ids[n] = [l contextID];
      lv[n] = ((double (*)(id, SEL))objc_msgSend)(l, @selector(level));
      n++;
    }
  }
  uint32_t main = n ? ids[0] : 0;
  if (main != gMainContextID) {
    VLOG("scene layers: %zu, main CAContext id 0x%x", n, main);
  }
  gMainContextID = main;
  if (gLayersCB) {
    gLayersCB(ids, lv, n, gLayersCtx);
  }
}

@interface SRFakeHost : NSObject
@end
@implementation SRFakeHost
- (void)handshakeWithRemnants:(id)remnants {
  VLOG("host <- handshakeWithRemnants: %s", [[remnants description] UTF8String]);
}
- (void)sceneID:(id)sid didUpdateClientSettingsWithDiff:(id)diff transitionContext:(id)tc completion:(void (^)(id))c {
  VLOG("host <- sceneID:%s didUpdateClientSettingsWithDiff: %s context: %s", [[sid description] UTF8String],
       [[diff description] UTF8String], [[tc description] UTF8String]);
  SRReportLayers();
  SRAnswerOrientationRequests(tc);
  if (c) {
    c(nil);
  }
}
- (void)sceneID:(id)sid didReceiveActions:(NSSet *)actions forExtension:(id)ext {
  VLOG("host <- sceneID:%s didReceiveActions: %s", [[sid description] UTF8String], [[actions description] UTF8String]);
}
- (void)sceneID:(id)sid invalidateWithContext:(id)ctx clientError:(id)err {
  VLOG("host <- sceneID:%s invalidateWithContext: err=%s", [[sid description] UTF8String], [[err description] UTF8String]);
}
- (void)sceneID:(id)sid sendMessage:(id)msg withResponse:(id)resp {
  VLOG("host <- sceneID:%s sendMessage: %s", [[sid description] UTF8String], [[msg description] UTF8String]);
  SRCallBlockWithNils(resp);
}
- (void)sceneID:(id)sid handleInvocation:(id)inv completion:(id)c {
  VLOG("host <- sceneID:%s handleInvocation:", [[sid description] UTF8String]);
  SRCallBlockWithNils(c);
}
- (void)workspaceID:(id)wid sendActions:(id)actions completion:(id)c {
  VLOG("host <- workspaceID:sendActions: %s", [[actions description] UTF8String]);
  SRCallBlockWithNils(c);
}
- (void)requestSceneWithOptions:(id)opts completion:(id)c {
  LOG("host <- requestSceneWithOptions: %s (unsupported)", [[opts description] UTF8String]);
  SRCallBlockWithNils(c);
}
- (void)createSceneWithOptions:(id)opts completion:(id)c {
  LOG("host <- createSceneWithOptions: %s (unsupported)", [[opts description] UTF8String]);
  SRCallBlockWithNils(c);
}
// catch-all so an unexpected message can't crash the app
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s {
  NSMethodSignature *m = [super methodSignatureForSelector:s];
  return m ?: [NSMethodSignature signatureWithObjCTypes:"v@:@@@@"];
}
- (void)forwardInvocation:(NSInvocation *)inv {
  VLOG("host <- UNHANDLED %s", sel_getName(inv.selector));
}
@end

// ---------------------------------------------------------------- fake BSServiceConnection (also acts as its own config)
@interface SRFakeConnection : NSObject
@property (strong) id localTarget, queue, interface, serviceQuality, activationHandler, interruptionHandler, invalidationHandler, batchingHandler;
@end
@implementation SRFakeConnection
- (void)configure:(void (^)(id))block {
  if (block) {
    block(self);
  }
}
- (void)activate {
  VLOG("conn activate");
}
- (void)invalidate {
  VLOG("conn invalidate");
}
- (id)remoteTarget {
  return gHost;
}
- (id)immediateMessagingRemoteTargetWithLaunchingAssertionAttributes:(id)a {
  return gHost;
}
- (id)activeMessageBatch {
  return nil;
}
- (id)remoteToken {
  return nil;
}
- (id)remoteProcess {
  return nil;
}
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s {
  NSMethodSignature *m = [super methodSignatureForSelector:s];
  return m ?: [NSMethodSignature signatureWithObjCTypes:"@@:@@@@"];
}
- (void)forwardInvocation:(NSInvocation *)inv {
  VLOG("conn <- UNHANDLED %s", sel_getName(inv.selector));
  id nilv = nil;
  if (inv.methodSignature.methodReturnLength == sizeof(id)) {
    [inv setReturnValue:&nilv];
  }
}
@end

// ---------------------------------------------------------------- scene settings
static SRPosture SRPostureSet(void) {
  NSUInteger i = [@[ @"partially-open", @"open" ] indexOfObject:SRSetting(@"posture") ?: @""];
  return i == NSNotFound ? SRPostureClosed : SRPosturePartiallyOpen + (SRPosture)i;
}

// FrontBoard makes no configuration of a CADisplay that isn't the main one.
static id SRInnerDisplay(void) {
  CGSize size = SRScenesInnerSize(), pixels = CGSizeMake(size.width * gScale, size.height * gScale);
  id builder = [[NSClassFromString(@"FBSDisplayConfigurationBuilder") alloc] initWithConfiguration:gCover];
  id mode = [[gCover currentMode] _copyWithOverrideSize:size];
  [builder setUniqueIdentifier:@"primary-1"];
  [builder setUIKitMainLike];
  [builder setCurrentMode:mode preferredMode:mode otherModes:nil];
  [builder setPixelSize:pixels nativeBounds:(CGRect){ .size = pixels } bounds:(CGRect){ .size = size }];
  NSError *error;
  id display = [builder buildConfigurationWithError:&error];
  if (!display) {
    LOG("no screen inside the phone: %s", error.description.UTF8String);
  }
  return display;
}

static void SRApplySettings(id<SRMutableSceneSettings> s) {
  gPosture = SRPostureSet();
  CGSize size = gInside ? SRScenesInnerSize() : CGSizeMake(gW, gH);
  if (gInside || gInner) {
    gInner = gInner ?: SRInnerDisplay();
    [s setDisplayConfiguration:gInside ? gInner : gCover];
  }
  UIInterfaceOrientation orient = gOrientation = SRResolveOrientation();
  [s setFrame:(CGRect){ .size = size }];
  [s setLevel:1];
  [s setInterfaceOrientation:orient];
  if ([(id)s respondsToSelector:@selector(setDeactivationReasons:)]) {
    [s setDeactivationReasons:0];
    [s setDeviceOrientation:SRDeviceOrientation()];
    Class resolver = NSClassFromString(@"BSCanonicalOrientationMapResolver");
    if (resolver && [(id)s respondsToSelector:@selector(setInterfaceOrientationMapResolver:)]) {
      [s setInterfaceOrientationMode:gInside ? SR_ORIENTATION_MODE_ALWAYS_ALL : SR_ORIENTATION_MODE_DYNAMIC];
      [s setInterfaceOrientationMapResolver:[[resolver alloc] initWithTargetOrientation:gInside ? orient : SRDeviceOrientation() currentOrientation:orient]];
    }
    [s setUserInterfaceStyle:[SRSetting(@"appearance") isEqualToString:@"dark"] ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight];
    [s setAccessibilityContrast:[SRSetting(@"increase-contrast") isEqualToString:@"on"] ? UIAccessibilityContrastHigh : UIAccessibilityContrastNormal];
    [s setCanShowAlerts:YES];
    [s setPersistenceIdentifier:gSceneID];
    SRShellApplySettings(s, size, orient, gStatusBarHidden, gPosture, gInside, gArrived);
  }
}

static void SRScenesFill(id transitionContext, NSSet *actions);
static void SRUpdate(dispatch_block_t done);
// SpringBoard tells an app where the bars are on its other screen, then moves it there, and only then tells it that the fold
// divides the screen.
static void SRFollowPosture(dispatch_block_t done) {
  SRWorkspaceAsync(^{
    BOOL moves = gInside != (gPosture != SRPostureClosed);
    if (moves || !gArrived) {
      gInside ^= moves;
      gArrived = !moves;
      SRUpdate(done);
    } else if (done) {
      done();
    }
  });
}
static _Atomic int gChanging;
BOOL SRScenesChanging(void) {
  return gChanging > 0;
}
void SRScenesSettingsChanged(BOOL turned) {
  if (gCurrentSettings) {
    gChanging++;
    SRWorkspaceAsync(^{
      if (turned) {
        gRequested = UIInterfaceOrientationUnknown;
      }
      SRUpdate(^{
        dispatch_async(dispatch_get_main_queue(), ^{
          gChanging--;
        });
      });
    });
  }
}

static void SRCreateScene(void) {
  Class ParamsC = NSClassFromString(@"FBSMutableSceneParameters");
  Class IdentityC = NSClassFromString(@"FBSSceneIdentity");
  id spec = [NSClassFromString(@"UIApplicationSceneSpecification") specification];
  id params = [ParamsC parametersForSpecification:spec];
  // UIScreen.mainScreen is backed by the render server's FBSDisplayConfiguration; the scene must use the same display
  // identity.
  id dc = gCover = [[UIScreen mainScreen] displayConfiguration];
  if (dc) {
    [params setDisplay:dc];
  }
  gInside = SRPostureSet() != SRPostureClosed;
  gArrived = !gInside;
  [params updateSettingsWithBlock:^(id s) {
    SRApplySettings(s);
    [s setForeground:YES];
  }];
  gCurrentSettings = [[params settings] copy];
  id identity = gIdentity = [IdentityC identityForIdentifier:gSceneID workspaceIdentifier:@"com.apple.frontboard.systemappservices"];
  id tc = [NSClassFromString(@"UIApplicationSceneTransitionContext") new];
  SRScenesFill(tc, SRSystemLaunchActions());
  VLOG("createScene %s %gx%g@%g display=%s", gSceneID.UTF8String, gW, gH, gScale, dc ? "main" : "nil");
  [gScenesClient createSceneWithIdentity:identity parameters:params transitionContext:tc completion:^(id err) {
    if (err) {
      LOG("createScene err=%s", [[err description] UTF8String]);
    }
    SRFollowPosture(nil);
  }];
}

// What SpringBoard sends along with a scene's transition: URLs, activities and notifications to handle.
static void SRScenesFill(id transitionContext, NSSet *actions) {
  if (actions.count) {
    [transitionContext setActions:actions];
  }
  for (id action in actions) {
    id source = [action respondsToSelector:@selector(workspaceOriginatingProcess)] ? [action workspaceOriginatingProcess] : nil;
    if (source) {
      [transitionContext setPayload:@{ UIApplicationLaunchOptionsSourceApplicationKey: [source bundleIdentifier] }];
    }
  }
}

// On the workspace queue: the scene's settings as `change` makes them, and `actions` for the app to handle with them.
static void SRSendSettings(void (^change)(id settings), NSSet *actions, dispatch_block_t done) {
  id m = [gCurrentSettings mutableCopy];
  change(m);
  id newSettings = [m copy];
  id diff = [NSClassFromString(@"FBSSceneSettingsDiff") diffFromSettings:gCurrentSettings toSettings:newSettings];
  gCurrentSettings = newSettings;
  id tc = [NSClassFromString(@"UIApplicationSceneTransitionContext") new];
  SRScenesFill(tc, actions);
  [gScenesClient sceneID:gIdentity updateWithSettingsDiff:diff transitionContext:tc completion:^(id err) {
    if (err) {
      LOG("updateScene err=%s", [[err description] UTF8String]);
    }
    if (done) {
      done();
    }
  }];
}

static void SRUpdate(dispatch_block_t done) {   // on the workspace queue
  SRSendSettings(^(id s) {
    SRApplySettings(s);
  }, nil, ^{
    SRFollowPosture(done);
  });
  VLOG("updateScene %gx%g orient=%ld", gW, gH, (long)gOrientation);
  SRReportClientSettings(SRClientSettings());
}

// Public helper for the integrator: change the scene's size and apply the settings (call on any thread).
__attribute__((visibility("default")))
void SRScenesUpdate(CGFloat w, CGFloat h) {
  SRWorkspaceAsync(^{
    gW = w;
    gH = h;
    SRUpdate(nil);
  });
}

void SRScenesSend(BOOL foreground, NSSet *actions, dispatch_block_t done) {
  SRWorkspaceAsync(^{
    VLOG("sendActions fg=%d %s", foreground, [[actions valueForKey:@"class"] description].UTF8String ?: "");
    SRSendSettings(^(id<SRMutableSceneSettings> s) {
      [s setForeground:foreground];
    }, actions, done);
  });
}

void SRScenesTerminate(void) {
  if (!gScenesClient) {   // it has started itself again and has no scene yet
    kill(getpid(), SIGTERM);
    return;
  }
  SRWorkspaceAsync(^{
    VLOG("willTerminate");
    [gScenesClient willTerminateWithTransitionContext:[NSClassFromString(@"UIApplicationSceneTransitionContext") new]];
  });
}

void SRSetIvar(id obj, const char *name, id value) {
  if (!SRSetIvarIfPresent(obj, name, value)) {
    LOG("missing ivar %s on %s", name, object_getClassName(obj));
    abort();
  }
}
static BOOL SRSetIvarIfPresent(id obj, const char *name, id value) {
  Ivar iv = class_getInstanceVariable(object_getClass(obj), name);
  if (iv) {
    object_setIvarWithStrongDefault(obj, iv, value);
  }
  return iv != NULL;
}

// Runs `block` on the FBSWorkspace queue, where FrontBoardServices expects its scene calls: a BSServiceDispatchQueue
// since iOS 26, a plain dispatch queue before (iOS 18).
static void SRWorkspaceAsync(dispatch_block_t block) {
  id q = [gWorkspace valueForKey:@"_queue"];
  if ([q respondsToSelector:@selector(performAsync:)]) {
    [q performAsync:block];
  } else {
    dispatch_async(q, block);
  }
}
static void SRWorkspaceSync(dispatch_block_t block) {
  id q = [gWorkspace valueForKey:@"_queue"];
  if ([q respondsToSelector:@selector(performAsyncAndWait:)]) {
    [q performAsyncAndWait:block];
  } else {
    dispatch_sync(q, block);
  }
}

// ---------------------------------------------------------------- FBSWorkspaceInitialize hook
extern id FBSWorkspaceInitialize(id options);
static id my_FBSWorkspaceInitialize(id options) {
  id ws = FBSWorkspaceInitialize(options);
  if (!SRModuleOn(SRModuleScenes) || SRProcessRole() != SRRoleApp) {   // SpringBoard makes the scenes
    return ws;
  }
  gWorkspace = ws;
  id q = [ws valueForKey:@"_queue"];          // "com.apple.frontboardservices.workspace" (SRWorkspaceAsync)
  id cq = [ws valueForKey:@"_callOutQueue"];  // UIKit's main-thread callout queue
  gHost = [SRFakeHost new];
  gConn = [SRFakeConnection new];
  // FBSWorkspaceScenesClient's initializers, queue_activate and _queue_sendHandshake are objc_direct (not callable
  // via objc_msgSend), so build the object by hand: alloc + ivars exactly as
  // -_initWithIdentifier:connection:queue:calloutQueue:workspace: and a completed handshake would leave them.
  Class IdC = NSClassFromString(@"FBSWorkspaceScenesClientIdentifier");
  id ident = [IdC new];
  // FBSSceneIdentityToken needs a non-nil host endpoint; a BoardServices "null endpoint" for the workspace service
  // is a valid object that never connects (nothing ever connects it here anyway).
  id ep = [NSClassFromString(@"BSServiceConnectionEndpoint")
      nullEndpointForService:[NSClassFromString(@"FBSWorkspaceServiceSpecification") identifier] instance:nil];
  SRSetIvar(ident, "_hostEndpoint", ep);
  SRSetIvar(ident, "_description", @"skyroom-local-host");
  id c = class_createInstance(NSClassFromString(@"FBSWorkspaceScenesClient"), 0);
  SRSetIvar(c, "_workspace", ws);
  SRSetIvar(c, "_workspaceDelegate", [ws delegate]);
  SRSetIvar(c, "_queue", q);
  SRSetIvar(c, "_callOutQueue", cq);
  SRSetIvar(c, "_connection", gConn);
  SRSetIvar(c, "_identifier", ident);
  SRSetIvar(c, "_scenesByIdentity", [NSMutableDictionary dictionary]);
  SRSetIvar(c, "_clientSettingsByIdentity", [NSMutableDictionary dictionary]);
  SRSetIvar(c, "_reconnectingScenes", [NSHashTable hashTableWithOptions:NSPointerFunctionsWeakMemory]);
  SRSetIvar(c, "_pendedSendBlocks", nil); // nil == handshake done (sends go straight to the remote target)
  SRSetIvarIfPresent(c, "_hostEvent_pendingEvents", [NSMutableArray array]);   // iOS 26+
  SRSetIvar(c, "_reportingLock_scenesByIdentity", [NSMutableDictionary dictionary]);
  SRSetIvar(c, "_handshakeLock_remoteTarget", gHost);
  [c setValue:@YES forKey:@"_activated"];
  gScenesClient = c;
  [ws _registerSource:c]; // -> -[FBSWorkspace _queue_registerSource:] on the workspace queue
  [gHost handshakeWithRemnants:nil];
  VLOG("local scenes source registered: %s", [[gScenesClient description] UTF8String]);
  SRWorkspaceSync(^{
    SRCreateScene();
  });
  return ws;
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  void *n, *o;
} interposers[] = {
  { (void *)my_FBSWorkspaceInitialize, (void *)FBSWorkspaceInitialize },
};

void SRScenesStart(void) {
  gVerbose = getenv("SCENES_VERBOSE") != NULL;
  if (SRProcessRole() == SRRoleApp) {
    SRShellStart();
  }
  SRBackBoardEndpointStart();
  SRTypesStart();
  const char *e;
  // the display's size (the device type's screen, in pixels), unless SCENES_* say otherwise
  if ((e = getenv("SIMULATOR_MAINSCREEN_SCALE")) && atof(e) > 0) {
    gScale = atof(e);
  }
  if ((e = getenv("SIMULATOR_MAINSCREEN_WIDTH")) && atof(e) > 0) {
    gW = atof(e) / gScale;
  }
  if ((e = getenv("SIMULATOR_MAINSCREEN_HEIGHT")) && atof(e) > 0) {
    gH = atof(e) / gScale;
  }
  if ((e = getenv("SCENES_W"))) {
    gW = atof(e);
  }
  if ((e = getenv("SCENES_H"))) {
    gH = atof(e);
  }
  if ((e = getenv("SCENES_SCALE"))) {
    gScale = atof(e);
  }
  gSceneID = [NSString stringWithFormat:@"sceneID:%@-default", NSBundle.mainBundle.bundleIdentifier ?: @"app"];
}
