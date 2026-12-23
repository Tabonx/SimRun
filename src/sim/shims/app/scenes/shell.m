// shell — see shell.h. simshell reads the values from the runtime's SpringBoard once per runtime and device; its file
// is in the shared data directory (docs/scenes.md).
#import "shell.h"
#import "../../../simshell/shell.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <spawn.h>
#include <sys/wait.h>

#define LOG(fmt, ...) fprintf(stderr, "[scenes] " fmt "\n", ##__VA_ARGS__)
#define STATUS_BAR_AVOIDANCE_WIDTH 76

extern char **environ;
extern xpc_object_t xpc_create_from_serialization(const void *bytes, size_t size);
extern CFTypeRef MGCopyAnswer(CFStringRef question);

@interface NSObject (SRShell)
+ (id)coderWithMessage:(xpc_object_t)message;
- (id)decodeObjectOfClass:(Class)c forKey:(NSString *)key;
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
+ (double)heightForStyle:(long long)style orientation:(long long)orientation inWindow:(id)window isAzulBLinked:(BOOL)linked;
+ (double)heightForStyle:(long long)style orientation:(long long)orientation;
- (void)_addSceneExtension:(Class)extension;
@end
@protocol SRShellSettings
- (void)setStatusBarHeight:(double)height;
- (void)setDefaultStatusBarHeight:(double)height forOrientation:(long long)orientation;
- (void)setStatusBarAvoidanceFrame:(CGRect)frame;
- (void)setStatusBarParts:(long long)parts;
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
@end

// ---------- simshell's answers
static NSString *gCache;
static pid_t gAsking;

static id Answer(NSString *key, NSString *className) {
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
  Class c = NSClassFromString(className);
  @synchronized(coder) {
    return c ? [coder decodeObjectOfClass:c forKey:key] : nil;
  }
}

static void AskSimshell(void) {
  const char *build = getenv("SIMULATOR_RUNTIME_BUILD_VERSION"), *model = getenv("SIMULATOR_MODEL_IDENTIFIER");
  const char *data = getenv("SIMULATOR_SHARED_RESOURCES_DIRECTORY");
  Dl_info self;
  if (!build || !model || !data || !dladdr((void *)AskSimshell, &self)) {
    return;
  }
  NSString *dir = [@(data) stringByAppendingPathComponent:@"Library/Caches/dev.simrun.shell"];
  gCache = [dir stringByAppendingFormat:@"/%s-%s-%sx%s-%d", build, model, getenv("SIMULATOR_MAINSCREEN_WIDTH") ?: "",
                                        getenv("SIMULATOR_MAINSCREEN_HEIGHT") ?: "", SR_SHELL_VERSION];
  if (access(gCache.fileSystemRepresentation, R_OK) == 0) {
    return;
  }
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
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

static double StatusBarHeight(UIInterfaceOrientation orientation) {
  Class c = NSClassFromString(@"UIStatusBar_Modern");
  return [c respondsToSelector:@selector(heightForStyle:orientation:inWindow:isAzulBLinked:)]
      ? [c heightForStyle:0 orientation:orientation inWindow:nil isAzulBLinked:NO] : [c heightForStyle:0 orientation:orientation];
}

void SRShellApplySettings(id settings, CGSize size, long orientation) {
  id<SRShellSettings> s = settings;
  id edges = EdgeInfo();
  id home = [edges homeAffordanceOverlayAllowance];
  BOOL pad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
  double portrait = StatusBarHeight(UIInterfaceOrientationPortrait);
  double landscape = pad ? StatusBarHeight(UIInterfaceOrientationLandscapeRight) : 0;   // an iPhone has none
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
  [s setStatusBarAvoidanceFrame:CGRectMake((width - STATUS_BAR_AVOIDANCE_WIDTH) / 2, 0, STATUS_BAR_AVOIDANCE_WIDTH, height ?: portrait)];
  double radius = [Answer(SR_SHELL_DEVICE, @"UISDeviceContext") deviceInfoFloatValueForKey:@"UISDeviceContextDeviceCornerRadiusKey"];
  if (radius && [settings respondsToSelector:@selector(setCornerRadiusConfiguration:)]) {
    [s setCornerRadiusConfiguration:[[NSClassFromString(@"BSCornerRadiusConfiguration") alloc] initWithCornerRadius:radius]];
  }
  id resolver;
  if ((resolver = Answer(SR_SHELL_SAFE_AREA, @"_UISceneSafeAreaEdgeInsetResolver")) && [settings respondsToSelector:@selector(setSafeAreaEdgeInsetResolver:)]) {
    [s setSafeAreaEdgeInsetResolver:resolver];
  }
  if ((resolver = Answer(SR_SHELL_BAR_SIZES, @"_UISceneBarSizeClassResolver")) && [settings respondsToSelector:@selector(setBarSizeClassResolver:)]) {
    [s setBarSizeClassResolver:resolver];
  }
  if (Answer(SR_SHELL_VERTICAL_BARS, @"NSNumber") && [settings respondsToSelector:@selector(setSystemProvidesVerticalBars:)]) {
    [s setSystemProvidesVerticalBars:YES];
    [s setSafeAreaCornerInsetResolver:Answer(SR_SHELL_SAFE_CORNERS, @"_UISceneSafeAreaCornerInsetResolver")];
    [s setBarPositionResolver:Answer(SR_SHELL_BAR_POSITIONS, @"_UISceneBarPositionResolver")];
  }
  if ((resolver = Answer(SR_SHELL_BAR_ALIGNMENTS, @"_UISceneBarAlignmentsResolver")) && [settings respondsToSelector:@selector(setBarAlignmentResolver:)]) {
    [s setBarAlignmentResolver:resolver];
  }
}

void SRShellStart(void) {
  Method m = class_getInstanceMethod(NSClassFromString(@"UISApplicationSupportClient"),
                                     NSSelectorFromString(@"applicationInitializationContextWithParameters:"));
  if (!m || SRIsWatch()) {
    return;
  }
  AskSimshell();
  method_setImplementation(m, (IMP)sr_initializationContext);
}
