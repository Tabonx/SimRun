// simshell <file> — asks the runtime's own SpringBoard what it tells apps about this device's screen, and writes the
// answers to <file> (docs/scenes.md). SpringBoard keeps them in its code, per screen type, so this process loads
// SpringBoard.framework and calls it. That takes seconds: the scenes module runs it once per runtime and device.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>
#include <xpc/xpc.h>
#include "shell.h"

typedef struct {   // SpringBoard's SBWindowControlsLayout; all zero: a full-screen app without window controls
  long long kind;
  BOOL flag;
  CGPoint origin;
} SRWindowControls;

extern void *xpc_make_serialization(xpc_object_t object, size_t *size);

@interface NSObject (SRShell)
+ (id)coder;
- (void)encodeObject:(id)object forKey:(NSString *)key;
- (xpc_object_t)createMessage;
+ (id)sb_thisDeviceDisplayEdgeInfo;
+ (id)sb_thisDeviceDisplayShape;
+ (id)sb_defaultContext;
- (id)safeAreaEdgeInsetResolverForApplicationFrame:(CGRect)frame screenBounds:(CGRect)bounds activationSettings:(id)settings
    isNonFullScreenWindowInFullScreenAppsMode:(BOOL)window displayEdgeInfo:(id)info screenType:(NSUInteger)type
    supportsSolariumSafeAreas:(BOOL)solarium isFlexibleWindowingEnabled:(BOOL)windowing windowControlsLayout:(SRWindowControls)controls;
+ (id)barSizeClassResolverForScreenType:(NSUInteger)type isPhone:(BOOL)phone;
+ (id)barAlignmentsResolverForWindowControlsLayout:(SRWindowControls)controls supportsSolariumSafeAreas:(BOOL)solarium
                                        screenType:(NSUInteger)type;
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
  if (answer) {
    [Coder encodeObject:answer forKey:key];
  }
  return answer;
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

int main(int argc, char **argv) {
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
    Ask(SR_SHELL_SAFE_AREA, ^{
      return [[NSClassFromString(@"SBSafeAreaResolverUtility") new] safeAreaEdgeInsetResolverForApplicationFrame:screen screenBounds:screen
          activationSettings:nil isNonFullScreenWindowInFullScreenAppsMode:NO displayEdgeInfo:edges screenType:type
          supportsSolariumSafeAreas:NO isFlexibleWindowingEnabled:NO windowControlsLayout:none];
    });
    Class bars = NSClassFromString(@"SBSceneBarPositionResolverUtility");
    Ask(SR_SHELL_BAR_SIZES, ^{
      return [bars barSizeClassResolverForScreenType:type isPhone:phone];
    });
    Ask(SR_SHELL_BAR_ALIGNMENTS, ^{
      return [bars barAlignmentsResolverForWindowControlsLayout:none supportsSolariumSafeAreas:NO screenType:type];
    });
    size_t size = 0;
    void *bytes = xpc_make_serialization([Coder createMessage], &size);
    NSData *data = [NSData dataWithBytesNoCopy:bytes length:size];
    return [data writeToFile:@(argv[1]) atomically:YES] ? 0 : 1;
  }
}
