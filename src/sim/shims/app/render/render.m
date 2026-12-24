// render — app.dylib's render module: rendering inside the sim app (SIM platform).
//   1. start the sim-QuartzCore render server in-process (what backboardd does), before the scenes module starts: the
//      app's UIScreen and scene take the render server's main display.
//   2. act as the scene host (SpringBoard's job): a displayable CAContext on the main display whose root is a
//      CALayerHost per scene layer context id reported by the scenes module.
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import "app.h"
#include "pace.h"
#include <dlfcn.h>
#include "scenes/scenes.h"

@interface CAWindowServer : NSObject + (instancetype)serverWithOptions:(NSDictionary *)o;
@property (readonly) NSArray *displays;
@end
@interface CAContext : NSObject + (instancetype)remoteContextWithOptions:(NSDictionary *)o;
@property (strong) CALayer *layer;
@property (readonly) uint32_t contextId;
@end
@interface CALayerHost : CALayer @property uint32_t contextId;
@end
extern NSString *kCAContextDisplayable;

static CAWindowServer *gServer;
static CAContext *gHostCtx;
static CALayer *gHostRoot, *gScreen;   // the display in pixels, and on it the screen in points, turned as the interface is
static long gOrientation = 1;
static NSMutableArray<NSNumber *> *gHosted;
static CGSize gPixels;
static CGFloat gScale = 3;

static void LOGF(NSString *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  fprintf(stderr, "[render] %s\n", s.UTF8String);
}

static NSArray<NSNumber *> *gScene = @[];
static uint32_t gOverlay;

static bool landscape(void) {
  return gOrientation == 3 || gOrientation == 4;
}
static CGRect screen_bounds(void) {
  CGFloat w = gPixels.width / gScale, h = gPixels.height / gScale;
  return landscape() ? CGRectMake(0, 0, h, w) : CGRectMake(0, 0, w, h);
}
static void lay_out_screen(void) {
  CGFloat angle = gOrientation == 2 ? M_PI : gOrientation == 3 ? M_PI_2 : gOrientation == 4 ? -M_PI_2 : 0;
  gScreen.bounds = screen_bounds();
  gScreen.position = CGPointMake(gPixels.width / 2, gPixels.height / 2);
  gScreen.transform = CATransform3DRotate(CATransform3DMakeScale(gScale, gScale, 1), angle, 0, 0, 1);
  for (CALayer *host in gScreen.sublayers) {
    host.frame = gScreen.bounds;
  }
}

static void host_layers(void) {
  NSArray<NSNumber *> *ids = gOverlay ? [gScene arrayByAddingObject:@(gOverlay)] : gScene;
  if ([ids isEqual:gHosted]) {
    return;
  }
  gHosted = [ids mutableCopy];
  if (!gHostCtx) {
    gHostCtx = [CAContext remoteContextWithOptions:@{ kCAContextDisplayable: @YES }];
    gHostRoot = [CALayer layer];
    gHostRoot.anchorPoint = CGPointZero;
    gHostRoot.bounds = CGRectMake(0, 0, gPixels.width, gPixels.height);
    CGFloat black[4] = {0, 0, 0, 1};
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    gHostRoot.backgroundColor = CGColorCreate(cs, black);
    CGColorSpaceRelease(cs);
    gScreen = [CALayer layer];
    [gHostRoot addSublayer:gScreen];
    gHostCtx.layer = gHostRoot;
  }
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  gScreen.sublayers = nil;
  for (NSNumber *n in ids) {   // ids arrive ordered by level (bottom -> top)
    CALayerHost *h = [CALayerHost layer];
    h.contextId = n.unsignedIntValue;
    [gScreen addSublayer:h];
  }
  lay_out_screen();
  [CATransaction commit];
  [CATransaction flush];
  LOGF(@"hosting scene layers %@ in display context %u", ids, gHostCtx.contextId);
}

static void layers_cb(const uint32_t *ids, const double *levels, size_t n, void *ctx) {
  NSMutableArray *a = [NSMutableArray array];
  for (size_t i = 0; i < n; i++) {
    [a addObject:@(ids[i])];
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    gScene = a;
    host_layers();
  });
}

void SRRenderSetOverlay(uint32_t contextID) {
  gOverlay = contextID;
  host_layers();
}

void SRRenderSetKeyboard(uint32_t contextID) {
  static CALayerHost *keyboard;
  if (!keyboard) {
    keyboard = [CALayerHost layer];
    keyboard.anchorPoint = CGPointZero;
    keyboard.bounds = CGRectMake(0, 0, gPixels.width / gScale, gPixels.height / gScale);
    keyboard.transform = CATransform3DMakeScale(gScale, gScale, 1);
    [gHostRoot addSublayer:keyboard];
  }
  keyboard.contextId = contextID;
}

static void *framebuffer_function(const char *name) {
  const char *framework = getenv("SIMULATOR_FRAMEBUFFER_FRAMEWORK");
  void *simfb = framework ? dlopen(framework, RTLD_NOW | RTLD_NOLOAD) : NULL;
  return simfb ? dlsym(simfb, name) : NULL;
}

void SRRenderSetOrientation(long orientation) {
  if (orientation < 1 || orientation > 4 || orientation == gOrientation) {
    return;
  }
  gOrientation = orientation;
  void (*turnFrames)(long) = framebuffer_function("SimRunFBSetOrientation");
  if (turnFrames) {
    turnFrames(orientation);
  }
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  lay_out_screen();
  [CATransaction commit];
  [CATransaction flush];
}

void SRRenderStart(void) {
  gServer = [NSClassFromString(@"CAWindowServer") serverWithOptions:@{}];
  SRRenderPace(framebuffer_function("SimRunFBNextFrame"));
  id md = [NSClassFromString(@"CADisplay") valueForKey:@"mainDisplay"];
  CGRect b = CGRectZero;
  [(NSValue *)[md valueForKey:@"bounds"] getValue:&b size:sizeof b];
  gPixels = b.size.width > 0 ? b.size : CGSizeMake(1206, 2622);
  NSNumber *ps = [md valueForKey:@"pointScale"];
  if (ps.doubleValue > 0) {
    gScale = ps.doubleValue;
  }
  LOGF(@"render server %@ main display %@ %gx%g", gServer, [md valueForKey:@"name"], gPixels.width, gPixels.height);
  SRScenesSetLayersCallback(layers_cb, NULL);
  dispatch_async(dispatch_get_main_queue(), ^{
    uint32_t cid = SRScenesGetMainContextID();
    if (cid) {
      gScene = @[ @(cid) ];
      host_layers();
    }
  });
}
