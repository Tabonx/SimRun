// clock.m — the app's clock as scripts see it (native.clock, used by js/clock.js): determinism.dylib's, when the app was
// launched with a clock of its own (docs/determinism.md), else the Mac's.
#include <dlfcn.h>
#import "script.h"

typedef struct {
  double (*now)(void);
  double (*rate)(void);
  void (*setRate)(double);
  void (*setDate)(double, BOOL);
  void (*jump)(double);
  void (*after)(double, dispatch_block_t);
  void (*whenLaunched)(dispatch_block_t);
  NSArray *(*timers)(double);
} SRClock;

static const SRClock *Clock(void) {   // NULL: the app runs on the Mac's
  static SRClock clock;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    if (!getenv("CLOCK_RATE") && !getenv("CLOCK_DATE")) {
      return;
    }
    clock.now = dlsym(RTLD_DEFAULT, "SRClockNow");
    clock.rate = dlsym(RTLD_DEFAULT, "SRClockRate");
    clock.setRate = dlsym(RTLD_DEFAULT, "SRClockSetRate");
    clock.setDate = dlsym(RTLD_DEFAULT, "SRClockSetDate");
    clock.jump = dlsym(RTLD_DEFAULT, "SRClockJump");
    clock.after = dlsym(RTLD_DEFAULT, "SRClockAfter");
    clock.whenLaunched = dlsym(RTLD_DEFAULT, "SRClockWhenLaunched");
    clock.timers = dlsym(RTLD_DEFAULT, "SRClockTimers");
  });
  return clock.now ? &clock : NULL;
}

void SRScriptAfter(double ms, dispatch_block_t block) {
  const SRClock *clock = Clock();
  if (clock && clock->rate() == 0) {   // a manual clock passes while scripts wait
    clock->after(MAX(ms, 0) / 1e3, block);
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(ms, 0) * NSEC_PER_MSEC)), dispatch_get_main_queue(), block);
}
void SRScriptWhenLaunched(dispatch_block_t block) {
  if (Clock()) {
    Clock()->whenLaunched(block);
  } else {
    block();
  }
}

void SRInstallClockBindings(JSValue *native) {
  JSValue *clock = [SRJSValueClass() valueWithNewObjectInContext:native.context];
  clock[@"own"] = @(Clock() != NULL);
  // uptime(): ms by the clock the app's timers run on, which goes on while Date() is held
  clock[@"uptime"] = ^double(void) {
    return SRNowMS();
  };
  if (Clock()) {
    clock[@"now"] = ^double(void) {
      return Clock()->now() * 1e3;
    };
    clock[@"rate"] = ^double(void) {
      return Clock()->rate();
    };
    clock[@"setRate"] = ^(double rate) {
      Clock()->setRate(rate);
    };
    clock[@"setDate"] = ^(double ms, BOOL hold) {
      Clock()->setDate(ms / 1e3, hold);
    };
    clock[@"jump"] = ^(double ms) {
      Clock()->jump(ms / 1e3);
    };
    clock[@"timers"] = ^NSArray *(double ms) {
      return Clock()->timers(ms / 1e3);
    };
  }
  native[@"clock"] = clock;
}
