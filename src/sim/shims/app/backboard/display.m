// display.m — backboardd's display: its size, and the backlight (docs/scenes.md).
#import "app.h"
#import <Foundation/Foundation.h>
#include <notify.h>
#include "scenes/scenes.h"

#define LOG(fmt, ...) fprintf(stderr, "[scenes] " fmt "\n", ##__VA_ARGS__)

extern Boolean BKSDisplayServicesStart(void);
extern void GSSetMainScreenInfo(double pixelW, double pixelH, float scale, float orientation);
// backboardd publishes the backlight in this notify state (100 in a booted Simulator). At 0, the backlight is off,
// and on iOS 26.5 almost no animation is drawn: UIKit and SwiftUI still run them, but their frames aren't rendered, so
// views jump to their end state. With no notifyd every read failed and the default applied; now that simns runs
// notifyd, the state needs an owner. The registration is kept for the app's life, as backboardd keeps its own:
// notifyd drops a name's state when its last registration goes.
static void SRSetBacklightOn(void) {
  static const char *name = "com.apple.backboardd.backlight.changed";
  int token;
  uint32_t r = notify_register_check(name, &token);
  if (r == NOTIFY_STATUS_OK) {
    uint64_t state = 0;
    notify_get_state(token, &state);
    if (state != 100 && (r = notify_set_state(token, 100)) == NOTIFY_STATUS_OK) {
      notify_post(name);
    }
  }
  if (r != NOTIFY_STATUS_OK) {
    LOG("backlight state not set (notify status %u)", r);
  }
}
static Boolean my_BKSDisplayServicesStart(void) {
  if (!SRModuleOn(SRModuleScenes)) {
    return BKSDisplayServicesStart();
  }
  CGSize size = SRScenesSize();
  CGFloat scale = SRScenesScale();
  GSSetMainScreenInfo(size.width * scale, size.height * scale, (float)scale, 0.0f);
  SRSetBacklightOn();
  if (getenv("SCENES_VERBOSE")) {
    LOG("BKSDisplayServicesStart stubbed (main screen %gx%g px @%g)", size.width * scale, size.height * scale, scale);
  }
  return 1;
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  void *n, *o;
} interposers[] = {
  { (void *)my_BKSDisplayServicesStart, (void *)BKSDisplayServicesStart },
};
