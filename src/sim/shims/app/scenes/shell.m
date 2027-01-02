// shell — see shell.h. simshell reads the values from the runtime's SpringBoard once per runtime and device; its files
// are the same for every SkyRoom on the Mac (docs/fidelity.md).
#import "shell.h"
#import "hook.h"
#import "../statusbar/statusbar.h"
#import "../../../simshell/shell.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <spawn.h>
#include <sys/wait.h>

#define LOG(fmt, ...) fprintf(stderr, "[scenes] " fmt "\n", ##__VA_ARGS__)
#define STATUS_BAR_AVOIDANCE_WIDTH 76
#define STATUS_BAR_AT_THE_SIDE_HEIGHT 2   // what SpringBoard tells an app on an iPhone Duo
#define HALF_OPEN_ANGLE 130               // degrees, of Partially Open in Xcode's Device Hub

extern char **environ;
extern xpc_object_t xpc_create_from_serialization(const void *bytes, size_t size);
extern CFTypeRef MGCopyAnswer(CFStringRef question);

@interface NSObject (SRShell)
+ (id)coderWithMessage:(xpc_object_t)message;
- (id)decodeObjectOfClass:(Class)c forKey:(NSString *)key;
- (id)decodeCollectionOfClass:(Class)c containingClass:(Class)element forKey:(NSString *)key;
+ (id)mainDisplay;
- (id)initWithCADisplay:(id)display;
- (id)initWithDisplayConfiguration:(id)configuration;
+ (id)defaultDisplayEdgeInfo;
+ (id)specification;
- (id)defaultExtensions;
- (void)setDisplayEdgeInfo:(id)info;
- (void)setExclusionArea:(id)area;
- (void)setArtworkSubtype:(NSUInteger)subtype;
- (id)initWithMainDisplayContext:(id)main launchDisplayContext:(id)launch deviceContext:(id)device
       persistedSceneIdentifiers:(NSSet *)scenes supportAppSceneRequests:(BOOL)requests;
- (id)initWithDisplayContext:(id)display deviceContext:(id)device persistedSceneIdentifiers:(NSSet *)scenes supportAppSceneRequests:(BOOL)requests;
- (id)peripheryInsets;
- (id)safeAreaInsetsPortrait;
- (id)homeAffordanceOverlayAllowance;
- (double)topInset;
- (double)leftInset;
- (double)bottomInset;
- (double)rightInset;
- (double)deviceInfoFloatValueForKey:(NSString *)key;
- (id)initWithCornerRadius:(double)radius;
- (void)_addSceneExtension:(Class)extension;
@end
@protocol SRShellSettings
- (void)setStatusBarHeight:(double)height;
- (void)setDefaultStatusBarHeight:(double)height forOrientation:(long long)orientation;
- (void)setStatusBarAvoidanceFrame:(CGRect)frame;
- (void)setSafeAreaInsetsPortrait:(UIEdgeInsets)insets;
- (void)setSafeAreaInsetsPortraitUpsideDown:(UIEdgeInsets)insets;
- (void)setSafeAreaInsetsLandscapeLeft:(UIEdgeInsets)insets;
- (void)setSafeAreaInsetsLandscapeRight:(UIEdgeInsets)insets;
- (void)setPeripheryInsets:(UIEdgeInsets)insets;
- (void)setHomeAffordanceOverlayAllowance:(double)allowance;
- (void)setCornerRadiusConfiguration:(id)configuration;
- (void)setSafeAreaEdgeInsetResolver:(id)resolver;
- (void)setSafeAreaCornerInsetResolver:(id)resolver;
- (void)setBarPositionResolver:(id)resolver;
- (void)setSystemProvidesVerticalBars:(BOOL)vertical;
- (void)setBarAlignmentResolver:(id)resolver;
- (void)setBarSizeClassResolver:(id)resolver;
- (void)setSceneRegions:(NSArray *)regions;
- (void)setHorizontalSizeClassResolver:(id)resolver;
- (void)setSceneHingeState:(id)state;
@end

@interface NSObject (SRSceneRegion)   // iOS 27
+ (id)hingeStateFromBuilder:(void (^)(id builder))build;
- (void)setStatus:(long long)status;
- (void)setAngleDegrees:(double)degrees;
+ (id)regionWithIdentifier:(NSString *)identifier referenceFrame:(CGRect)frame type:(long long)type active:(BOOL)active
                   margins:(UIEdgeInsets)margins metadata:(NSDictionary *)metadata;
- (CGRect)rect;
@end
typedef NS_ENUM(long long, SRRegionType) { SRRegionExclusion = 1, SRRegionSurface = 2 };

// ---------- simshell's answers
static NSString *gCache;
static pid_t gAsking;

static id Coder(void) {
  static id coder;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    int status = 0;
    if (gAsking > 0 && (waitpid(gAsking, &status, 0) != gAsking || status)) {
      LOG("simshell failed (status 0x%x): the display's metrics are UIKit's defaults", status);
    }
    NSData *data = [NSData dataWithContentsOfFile:gCache];
    xpc_object_t message = data ? xpc_create_from_serialization(data.bytes, data.length) : nil;
    coder = message ? [NSClassFromString(@"BSXPCCoder") coderWithMessage:message] : nil;
  });
  return coder;
}

static id Answer(NSString *key, NSString *className) {
  Class c = NSClassFromString(className);
  id coder = Coder();
  @synchronized(coder) {
    return c ? [coder decodeObjectOfClass:c forKey:key] : nil;
  }
}

static NSArray *AnswerRegions(NSString *screen, long orientation, BOOL statusBarHidden, BOOL foldDivides) {
  Class c = NSClassFromString(@"_UISceneRegion");
  id coder = Coder();
  @synchronized(coder) {
    return c ? [coder decodeCollectionOfClass:NSArray.class containingClass:c
                                       forKey:[screen stringByAppendingFormat:SR_SHELL_REGIONS, orientation, statusBarHidden, foldDivides]] : nil;
  }
}

static void AskSimshell(void) {
  const char *build = getenv("SIMULATOR_RUNTIME_BUILD_VERSION"), *model = getenv("SIMULATOR_MODEL_IDENTIFIER");
  const char *metrics = getenv("SKYROOM_METRICS");
  Dl_info self;
  if (!build || !model || !metrics || !dladdr((void *)AskSimshell, &self)) {
    return;
  }
  gCache = [@(metrics) stringByAppendingFormat:@"/%s-%s-%sx%s@%g-%d", build, model, getenv("SIMULATOR_MAINSCREEN_WIDTH") ?: "",
                                            getenv("SIMULATOR_MAINSCREEN_HEIGHT") ?: "", atof(getenv("SIMULATOR_MAINSCREEN_SCALE") ?: "3"),
                                            SR_SHELL_VERSION];
  if (access(gCache.fileSystemRepresentation, R_OK) == 0) {
    return;
  }
  NSString *exe = [@(self.dli_fname).stringByDeletingLastPathComponent stringByAppendingPathComponent:@"simshell"];
  char *argv[] = { (char *)exe.fileSystemRepresentation, (char *)gCache.fileSystemRepresentation, NULL };
  size_t n = 0, k = 0;
  while (environ[n]) {
    n++;
  }
  char **env = calloc(n + 1, sizeof *env);
  for (size_t i = 0; i < n; i++) {
    if (strncmp(environ[i], "DYLD_INSERT_LIBRARIES=", 22)) {
      env[k++] = environ[i];
    }
  }
  int r = posix_spawn(&gAsking, argv[0], NULL, NULL, argv, env);
  free(env);
  if (r) {
    gAsking = 0;
    LOG("spawn %s: %s", argv[0], strerror(r));
  }
}

// ---------- the initialization context
static id EdgeInfo(void) {
  Class c = NSClassFromString(@"UISApplicationSupportDisplayEdgeInfo");
  id info = Answer(SR_SHELL_EDGES, @"UISApplicationSupportDisplayEdgeInfo");
  return info ?: [c respondsToSelector:@selector(defaultDisplayEdgeInfo)] ? [c defaultDisplayEdgeInfo] : nil;
}

// SpringBoard's reply to the request UIKit makes while it launches. UIScreen takes the display's edges from it, and tab
// bars and toolbars their distance from the home indicator.
static id sr_initializationContext(id self, SEL _cmd, id parameters) {
  id edges = EdgeInfo();
  if (!edges) {
    return nil;
  }
  id screen = [[NSClassFromString(@"FBSDisplayConfiguration") alloc] initWithCADisplay:[NSClassFromString(@"CADisplay") mainDisplay]];
  id display = [[NSClassFromString(@"UISMutableDisplayContext") alloc] initWithDisplayConfiguration:screen];
  [display setDisplayEdgeInfo:edges];
  NSDictionary *artwork = CFBridgingRelease(MGCopyAnswer(CFSTR("ArtworkTraits")));
  [display setArtworkSubtype:[artwork[@"ArtworkDeviceSubType"] unsignedIntegerValue]];
  [display setUserInterfaceStyle:UIUserInterfaceStyleLight];
  if ([display respondsToSelector:@selector(setExclusionArea:)]) {
    [display setExclusionArea:Answer(SR_SHELL_SENSOR_AREA, @"UISDisplaySingleRectShape")];
  }
  id device = Answer(SR_SHELL_DEVICE, @"UISDeviceContext");
  id context = [NSClassFromString(@"UISApplicationInitializationContext") alloc];
  return [context respondsToSelector:@selector(initWithMainDisplayContext:launchDisplayContext:deviceContext:persistedSceneIdentifiers:supportAppSceneRequests:)]
      ? [context initWithMainDisplayContext:display launchDisplayContext:nil deviceContext:device persistedSceneIdentifiers:nil supportAppSceneRequests:NO]
      : [context initWithDisplayContext:display deviceContext:device persistedSceneIdentifiers:nil supportAppSceneRequests:NO];
}

// ---------- the scene's settings
static UIEdgeInsets Insets(id wrapper) {
  return [wrapper respondsToSelector:@selector(topInset)]
      ? UIEdgeInsetsMake([wrapper topInset], [wrapper leftInset], [wrapper bottomInset], [wrapper rightInset]) : UIEdgeInsetsZero;
}

// The `height` points at the interface's top, on a screen of `size` that stays portrait.
static CGRect TopEdge(CGSize size, long orientation, CGFloat height) {
  switch (orientation) {
    case UIInterfaceOrientationPortraitUpsideDown:
      return CGRectMake(0, size.height - height, size.width, height);
    case UIInterfaceOrientationLandscapeRight:
      return CGRectMake(size.width - height, 0, height, size.height);
    case UIInterfaceOrientationLandscapeLeft:
      return CGRectMake(0, 0, height, size.height);
    default:
      return CGRectMake(0, 0, size.width, height);
  }
}

// What of the screen is covered, as SpringBoard's SBSceneRegionsUpdater says it. UIKit keeps popovers out of it, and an
// app finds it with -[UIView reservedRegionsOfKind:].
static NSArray *Regions(CGSize size, long orientation, CGFloat top, BOOL statusBar) {
  Class c = NSClassFromString(@"_UISceneRegion");
  if (![c respondsToSelector:@selector(regionWithIdentifier:referenceFrame:type:active:margins:metadata:)]) {
    return nil;
  }
  id (^region)(NSString *, CGRect, SRRegionType, UIEdgeInsets) = ^(NSString *name, CGRect frame, SRRegionType type, UIEdgeInsets margins) {
    return [c regionWithIdentifier:[@"com.apple.springboard." stringByAppendingString:name] referenceFrame:frame type:type active:YES
                           margins:margins metadata:nil];
  };
  NSMutableArray *regions = [NSMutableArray arrayWithObject:region(@"main", (CGRect){ .size = size }, SRRegionSurface, UIEdgeInsetsZero)];
  if (statusBar) {
    [regions addObject:region(@"statusBarOcclusion", TopEdge(size, orientation, top), SRRegionExclusion, UIEdgeInsetsZero)];
  }
  id sensors = Answer(SR_SHELL_SENSOR_AREA, @"UISDisplaySingleRectShape");
  if (sensors) {
    CGRect area = [sensors rect];
    UIEdgeInsets margins = UIEdgeInsetsZero;
    if (area.origin.y) {   // the Dynamic Island, with the room around it; a notch is just its frame
      CGFloat room = top - CGRectGetMaxY(area);
      margins = UIEdgeInsetsMake(area.origin.y, room, room, room);
      area = CGRectMake(area.origin.x - room, 0, area.size.width + 2 * room, top);
    }
    [regions addObject:region(@"cutout", area, SRRegionExclusion, margins)];
  }
  return regions;
}

// Two with the same status differ by their identifier, and an app would hear of a change.
static id Hinge(SRPosture posture) {
  static NSMutableDictionary<NSNumber *, id> *hinges;
  hinges = hinges ?: [NSMutableDictionary dictionary];
  id hinge = hinges[@(posture)] ?: [NSClassFromString(@"_UISceneHingeState") hingeStateFromBuilder:^(id state) {
    [state setStatus:posture];
    [state setAngleDegrees:posture == SRPostureClosed ? 0 : posture == SRPostureOpen ? 180 : HALF_OPEN_ANGLE];
  }];
  hinges[@(posture)] = hinge;
  return hinge;
}

void SRShellApplySettings(id settings, CGSize size, long orientation, BOOL statusBarHidden, SRPosture posture, BOOL inside, BOOL arrived) {
  id<SRShellSettings> s = settings;
  NSString *screen = inside ? SR_SHELL_INNER : @"", *next = posture == SRPostureClosed ? @"" : SR_SHELL_INNER;
  id (^answer)(NSString *, NSString *) = ^(NSString *key, NSString *className) {
    return Answer([screen stringByAppendingString:key], className);
  };
  id edges = EdgeInfo();
  id home = [edges homeAffordanceOverlayAllowance];
  BOOL pad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
  BOOL sideBars = answer(SR_SHELL_VERTICAL_BARS, @"NSNumber") != nil;
  double portrait = sideBars ? STATUS_BAR_AT_THE_SIDE_HEIGHT : SRStatusBarHeight(UIInterfaceOrientationPortrait);
  // An iPhone has none. One that closes is still in landscape when UIKit decides whether to hide the bar in portrait.
  BOOL closes = !inside && !arrived && !UIInterfaceOrientationIsLandscape(orientation);
  double landscape = pad ? SRStatusBarHeight(UIInterfaceOrientationLandscapeRight) : inside || closes ? portrait : 0;
  UIEdgeInsets safe = Insets([edges safeAreaInsetsPortrait]);
  if (!pad && !edges) {
    safe.top = portrait;
  }
  double bottom = safe.bottom ? 20 : 0;
  UIEdgeInsets sideways = pad ? safe : UIEdgeInsetsMake(0, bottom ? safe.top : 0, bottom, bottom ? safe.top : 0);
  for (Class e in [[NSClassFromString(@"UIApplicationSceneSpecification") specification] defaultExtensions]) {
    if ([settings respondsToSelector:@selector(_addSceneExtension:)]) {
      [settings _addSceneExtension:e];
    }
  }
  [s setSafeAreaInsetsPortrait:safe];
  [s setSafeAreaInsetsPortraitUpsideDown:safe];
  [s setSafeAreaInsetsLandscapeLeft:sideways];
  [s setSafeAreaInsetsLandscapeRight:sideways];
  [s setPeripheryInsets:Insets([edges peripheryInsets])];
  [s setHomeAffordanceOverlayAllowance:[home isKindOfClass:NSNumber.class] ? [home doubleValue] : 0];
  for (long o = UIInterfaceOrientationPortrait; o <= UIInterfaceOrientationLandscapeLeft; o++) {
    [s setDefaultStatusBarHeight:UIInterfaceOrientationIsLandscape(o) ? landscape : portrait forOrientation:o];
  }
  double width = UIInterfaceOrientationIsLandscape(orientation) ? size.height : size.width;
  double height = UIInterfaceOrientationIsLandscape(orientation) ? landscape : portrait;
  [s setStatusBarHeight:height];
  [s setStatusBarAvoidanceFrame:sideBars ? CGRectZero
      : CGRectMake((width - STATUS_BAR_AVOIDANCE_WIDTH) / 2, 0, STATUS_BAR_AVOIDANCE_WIDTH, height ?: portrait)];
  double radius = [Answer(SR_SHELL_DEVICE, @"UISDeviceContext") deviceInfoFloatValueForKey:@"UISDeviceContextDeviceCornerRadiusKey"];
  id corners = Answer([next stringByAppendingString:SR_SHELL_CORNERS], @"BSCornerRadiusConfiguration");
  if (radius && [settings respondsToSelector:@selector(setCornerRadiusConfiguration:)]) {
    [s setCornerRadiusConfiguration:corners ?: [[NSClassFromString(@"BSCornerRadiusConfiguration") alloc] initWithCornerRadius:radius]];
  }
  id resolver;
  if ((resolver = answer(SR_SHELL_SAFE_AREA, @"_UISceneSafeAreaEdgeInsetResolver")) && [settings respondsToSelector:@selector(setSafeAreaEdgeInsetResolver:)]) {
    [s setSafeAreaEdgeInsetResolver:resolver];
  }
  if ((resolver = answer(SR_SHELL_BAR_SIZES, @"_UISceneBarSizeClassResolver")) && [settings respondsToSelector:@selector(setBarSizeClassResolver:)]) {
    [s setBarSizeClassResolver:resolver];
  }
  if (sideBars && [settings respondsToSelector:@selector(setSystemProvidesVerticalBars:)]) {
    [s setSystemProvidesVerticalBars:YES];
    [s setSafeAreaCornerInsetResolver:answer(SR_SHELL_SAFE_CORNERS, @"_UISceneSafeAreaCornerInsetResolver")];
    [s setBarPositionResolver:Answer([next stringByAppendingString:SR_SHELL_BAR_POSITIONS], @"_UISceneBarPositionResolver")];
  }
  if ((resolver = answer(SR_SHELL_BAR_ALIGNMENTS, @"_UISceneBarAlignmentsResolver")) && [settings respondsToSelector:@selector(setBarAlignmentResolver:)]) {
    [s setBarAlignmentResolver:resolver];
  }
  if ((resolver = answer(SR_SHELL_WIDTH_CLASS, @"_UIUserInterfaceSizeClassResolver")) && [settings respondsToSelector:@selector(setHorizontalSizeClassResolver:)]) {
    [s setHorizontalSizeClassResolver:resolver];
  }
  if ([settings respondsToSelector:@selector(setSceneRegions:)]) {
    [s setSceneRegions:sideBars ? AnswerRegions(screen, orientation, statusBarHidden, inside && arrived && posture == SRPosturePartiallyOpen)
                                : Regions(size, orientation, MAX(safe.top, height), height && !statusBarHidden)];
  }
  if (sideBars && [settings respondsToSelector:@selector(setSceneHingeState:)]) {
    [s setSceneHingeState:Hinge(posture)];
  }
}

void SRShellStart(void) {
  Method m = SRMethod(NSClassFromString(@"UISApplicationSupportClient"), NSSelectorFromString(@"applicationInitializationContextWithParameters:"), "@@:@");
  if (!m) {
    return;
  }
  AskSimshell();
  method_setImplementation(m, (IMP)sr_initializationContext);
}
