// simshell <file> — asks the runtime's own SpringBoard what it tells apps about this device's screen, and writes the
// answers to <file> (docs/scenes.md). SpringBoard keeps them in its code, per screen type, so this process loads
// SpringBoard.framework and calls it. That takes a while: the scenes module runs it once per runtime and device.
#import <Foundation/Foundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>
#include <xpc/xpc.h>
#include "../shims/template/dyld.h"
#include "shell.h"

typedef struct {   // SpringBoard's SBWindowControlsLayout; all zero: a full-screen app without window controls
  long long kind;
  BOOL flag;
  CGPoint origin;
} SRWindowControls;

typedef struct {
  double topLeft, bottomLeft, bottomRight, topRight;
} SRCorners;

extern void *xpc_make_serialization(xpc_object_t object, size_t *size);

@interface NSObject (SRShell)
+ (id)mainDisplay;
- (CGRect)bounds;
+ (id)coder;
- (void)encodeObject:(id)object forKey:(NSString *)key;
- (void)encodeCollection:(id)collection forKey:(NSString *)key;
- (xpc_object_t)createMessage;
+ (id)sb_thisDeviceDisplayEdgeInfo;
+ (id)sb_thisDeviceDisplayShape;
+ (id)sb_defaultContext;
- (id)safeAreaEdgeInsetResolverForApplicationFrame:(CGRect)frame screenBounds:(CGRect)bounds activationSettings:(id)settings
    isNonFullScreenWindowInFullScreenAppsMode:(BOOL)window displayEdgeInfo:(id)info screenType:(NSUInteger)type
    supportsSolariumSafeAreas:(BOOL)solarium isFlexibleWindowingEnabled:(BOOL)windowing windowControlsLayout:(SRWindowControls)controls;
// iOS 27.3, and iPhones with bars at the side (iPhone Duo)
- (id)safeAreaEdgeInsetResolverForApplicationFrame:(CGRect)frame screenBounds:(CGRect)bounds activationSettings:(id)settings
    isNonFullScreenWindowInFullScreenAppsMode:(BOOL)window displayEdgeInfo:(id)info screenType:(NSUInteger)type isClassic:(BOOL)classic
    supportsSolariumSafeAreas:(BOOL)solarium isFlexibleWindowingEnabled:(BOOL)windowing windowControlsLayout:(SRWindowControls)controls
    isInSplitPIP:(BOOL)pip suppressesStatusBarSafeArea:(BOOL)suppresses supportsVerticalBar:(BOOL)vertical;
- (id)safeAreaCornerInsetResolverWithBucketedAvoidanceDetentsForScreenType:(NSUInteger)type windowScene:(id)scene
    suppressesStatusBarSafeArea:(BOOL)suppresses suppressVerticalAxisWhereDisfavored:(BOOL)disfavored supportsVerticalBar:(BOOL)vertical;
+ (BOOL)systemProvidesVerticalBarsForApplication:(id)application screenType:(NSUInteger)type;
+ (id)barPositionResolverForScreenType:(NSUInteger)type preferredLandscapeBarPosition:(long long)position isPhone:(BOOL)phone
    isVerticallyCompact:(BOOL)compact isContinuityDisplay:(BOOL)continuity;
+ (id)barSizeClassResolverForScreenType:(NSUInteger)type isPhone:(BOOL)phone;
+ (id)barSizeClassResolverForScreenType:(NSUInteger)type isPhone:(BOOL)phone systemProvidesVerticalBars:(BOOL)vertical;   // iOS 27.3
+ (id)barAlignmentsResolverForWindowControlsLayout:(SRWindowControls)controls supportsSolariumSafeAreas:(BOOL)solarium
                                        screenType:(NSUInteger)type;
// iPhone Duo
- (id)initWithFixedUserInterfaceSizeClass:(long)sizeClass;
- (id)sbh_initWithCornerMetrics:(SRCorners)corners;
- (id)_initWithWindowScene:(id)scene;
- (CGRect)frameForSensorRegionInBounds:(CGRect)bounds orientation:(long)orientation prefersHorizontalStatusBar:(BOOL)horizontal;
+ (CGRect)statusBarOcclusionRectForWindowScene:(id)scene interfaceOrientation:(long)orientation screenType:(NSUInteger)type
    statusBarHidden:(BOOL)hidden statusBarAxis:(NSUInteger)axis inReferenceSpace:(BOOL)reference;
+ (id)regionWithIdentifier:(NSString *)identifier referenceFrame:(CGRect)frame type:(NSUInteger)type;
@end

// What SpringBoard asks its window scene to find what of the screen is covered.
@interface SRWindowScene : NSObject
@property CGRect _referenceBounds;
@property CGRect covered;   // by the status bar; empty: as much as SpringBoard reserves for it
@end
@implementation SRWindowScene
- (CGRect)_boundsForInterfaceOrientation:(long)orientation {
  CGSize size = self._referenceBounds.size;
  return CGRectMake(0, 0, orientation > 2 ? size.height : size.width, orientation > 2 ? size.width : size.height);
}
- (id)statusBarManager {
  return self;
}
- (CGRect)occlusionFrameForStatusBar:(id)bar {
  return _covered;
}
@end

static id Coder;

// Each answer on its own: a SpringBoard of another iOS that lacks one still gives the rest.
static id Ask(NSString *key, id (^question)(void)) {
  id answer = nil;
  @try {
    answer = question();
  } @catch (NSException *e) {
    fprintf(stderr, "[simshell] %s: %s\n", key.UTF8String, e.reason.UTF8String);
  }
  if ([answer isKindOfClass:NSArray.class]) {
    [Coder encodeCollection:answer forKey:key];
  } else if (answer) {
    [Coder encodeObject:answer forKey:key];
  }
  return answer;
}

// The screen, its camera and the status bar, as SBSceneRegionsUpdater has them on an iPhone Duo.
static NSArray *Regions(CGRect screen, NSUInteger type, long orientation, BOOL statusBarHidden) {
  CGRect camera = [[[NSClassFromString(@"SBSystemApertureLayoutMetrics") alloc] _initWithWindowScene:nil]
      frameForSensorRegionInBounds:screen orientation:1 prefersHorizontalStatusBar:NO];
  SRWindowScene *scene = [SRWindowScene new];
  scene._referenceBounds = screen;
  scene.covered = statusBarHidden ? camera : CGRectZero;
  CGRect bar = [NSClassFromString(@"SBSafeAreaResolverUtility") statusBarOcclusionRectForWindowScene:scene interfaceOrientation:orientation
      screenType:type statusBarHidden:statusBarHidden statusBarAxis:1 inReferenceSpace:YES];
  Class region = NSClassFromString(@"_UISceneRegion");
  return @[ [region regionWithIdentifier:@"com.apple.springboard.cover" referenceFrame:screen type:2],
            [region regionWithIdentifier:@"com.apple.springboard.coverCamera" referenceFrame:camera type:1],
            [region regionWithIdentifier:@"com.apple.springboard.statusBarOcclusion" referenceFrame:bar type:1] ];
}

// Without the page of "implemented in both" warnings SpringBoard's frameworks make objc print.
static void *LoadSpringBoard(void) {
  int log = dup(STDERR_FILENO), null = open("/dev/null", O_WRONLY);
  dup2(null, STDERR_FILENO);
  void *image = dlopen("/System/Library/PrivateFrameworks/SpringBoard.framework/SpringBoard", RTLD_NOW);
  dup2(log, STDERR_FILENO);
  close(null);
  close(log);
  return image;
}

// The answers are for the app's display: without the app there is none.
static void ExitWithApp(void) {
  static dispatch_source_t exits;
  exits = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, getppid(), DISPATCH_PROC_EXIT, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0));
  dispatch_source_set_event_handler(exits, ^{
    _exit(1);
  });
  dispatch_resume(exits);
  if (getppid() == 1) {
    _exit(1);
  }
}

int main(int argc, char **argv) {
  ExitWithApp();
  if (!SpeedUpPathSearch(mach_task_self(), (vm_address_t)SimDyld(__builtin_return_address(0)))) {
    fprintf(stderr, "[simshell] unknown dyld_sim: loading SpringBoard takes seconds\n");
  }
  if (argc != 2 || !LoadSpringBoard()) {
    fprintf(stderr, "[simshell] %s\n", argc == 2 ? dlerror() : "usage: simshell <file>");
    return 1;
  }
  @autoreleasepool {
    NSUInteger (*screenType)(void) = dlsym(RTLD_DEFAULT, "SBHScreenTypeForCurrentDevice");
    BOOL (*isPhone)(NSUInteger) = dlsym(RTLD_DEFAULT, "SBHScreenTypeIsPhone");
    NSUInteger type = screenType ? screenType() : 0;
    BOOL phone = isPhone ? isPhone(type) : YES;
    double scale = atof(getenv("SIMULATOR_MAINSCREEN_SCALE") ?: "3");
    CGRect screen = CGRectMake(0, 0, atof(getenv("SIMULATOR_MAINSCREEN_WIDTH") ?: "0") / scale,
                               atof(getenv("SIMULATOR_MAINSCREEN_HEIGHT") ?: "0") / scale);
    SRWindowControls none = {0};
    Coder = [NSClassFromString(@"BSXPCCoder") coder];
    id edges = Ask(SR_SHELL_EDGES, ^{
      return [NSClassFromString(@"UISApplicationSupportDisplayEdgeInfo") sb_thisDeviceDisplayEdgeInfo];
    });
    Ask(SR_SHELL_SENSOR_AREA, ^{
      return [NSClassFromString(@"UISDisplaySingleRectShape") sb_thisDeviceDisplayShape];
    });
    Ask(SR_SHELL_DEVICE, ^{
      return [NSClassFromString(@"UISDeviceContext") sb_defaultContext];
    });
    Class bars = NSClassFromString(@"SBSceneBarPositionResolverUtility");
    id safeArea = [NSClassFromString(@"SBSafeAreaResolverUtility") new];
    BOOL vertical = [bars respondsToSelector:@selector(systemProvidesVerticalBarsForApplication:screenType:)]
        && [bars systemProvidesVerticalBarsForApplication:nil screenType:type];
    Ask(SR_SHELL_SAFE_AREA, ^{
      if (vertical || ![safeArea respondsToSelector:@selector(safeAreaEdgeInsetResolverForApplicationFrame:screenBounds:
              activationSettings:isNonFullScreenWindowInFullScreenAppsMode:displayEdgeInfo:screenType:supportsSolariumSafeAreas:
              isFlexibleWindowingEnabled:windowControlsLayout:)]) {
        return [safeArea safeAreaEdgeInsetResolverForApplicationFrame:screen screenBounds:screen activationSettings:nil
            isNonFullScreenWindowInFullScreenAppsMode:NO displayEdgeInfo:edges screenType:type isClassic:NO supportsSolariumSafeAreas:NO
            isFlexibleWindowingEnabled:NO windowControlsLayout:none isInSplitPIP:NO suppressesStatusBarSafeArea:NO supportsVerticalBar:vertical];
      }
      return [safeArea safeAreaEdgeInsetResolverForApplicationFrame:screen screenBounds:screen
          activationSettings:nil isNonFullScreenWindowInFullScreenAppsMode:NO displayEdgeInfo:edges screenType:type
          supportsSolariumSafeAreas:NO isFlexibleWindowingEnabled:NO windowControlsLayout:none];
    });
    if (vertical) {
      Ask(SR_SHELL_VERTICAL_BARS, ^{
        return @YES;
      });
      Ask(SR_SHELL_SAFE_CORNERS, ^{
        return [safeArea safeAreaCornerInsetResolverWithBucketedAvoidanceDetentsForScreenType:type windowScene:nil
            suppressesStatusBarSafeArea:NO suppressVerticalAxisWhereDisfavored:NO supportsVerticalBar:YES];
      });
      Ask(SR_SHELL_BAR_POSITIONS, ^{
        return [bars barPositionResolverForScreenType:type preferredLandscapeBarPosition:0 isPhone:phone isVerticallyCompact:NO isContinuityDisplay:NO];
      });
      Ask(SR_SHELL_CORNERS, ^{
        SRCorners (*corners)(NSUInteger) = dlsym(RTLD_DEFAULT, "SBHDisplayCornerMetricsForScreenType");
        return corners ? [[NSClassFromString(@"BSCornerRadiusConfiguration") alloc] sbh_initWithCornerMetrics:corners(type)] : nil;
      });
      Ask(SR_SHELL_WIDTH_CLASS, ^{
        return [[NSClassFromString(@"_UIUserInterfaceSizeClassResolver") alloc] initWithFixedUserInterfaceSizeClass:1 /* compact */];
      });
      for (long orientation = 1; orientation <= 4; orientation++) {
        for (int hidden = 0; hidden <= 1; hidden++) {
          Ask([NSString stringWithFormat:SR_SHELL_REGIONS, orientation, hidden], ^{
            return Regions(screen, type, orientation, hidden);
          });
        }
      }
    }
    Ask(SR_SHELL_BAR_SIZES, ^{
      if ([bars respondsToSelector:@selector(barSizeClassResolverForScreenType:isPhone:systemProvidesVerticalBars:)]) {
        return [bars barSizeClassResolverForScreenType:type isPhone:phone systemProvidesVerticalBars:vertical];
      }
      return [bars barSizeClassResolverForScreenType:type isPhone:phone];
    });
    Ask(SR_SHELL_BAR_ALIGNMENTS, ^{
      return [bars barAlignmentsResolverForWindowControlsLayout:none supportsSolariumSafeAreas:NO screenType:type];
    });
    // The app shows the display. If it has quit, SpringBoard answered for a screen that isn't there, and the file would keep that.
    CGSize display = [(id)[NSClassFromString(@"CADisplay") mainDisplay] bounds].size;
    if (display.width != screen.size.width * scale || display.height != screen.size.height * scale) {
      fprintf(stderr, "[simshell] the display is %gx%g: the app has quit\n", display.width, display.height);
      return 1;
    }
    size_t size = 0;
    void *bytes = xpc_make_serialization([Coder createMessage], &size);
    NSData *data = [NSData dataWithBytesNoCopy:bytes length:size];
    return [data writeToFile:@(argv[1]) atomically:YES] ? 0 : 1;
  }
}
