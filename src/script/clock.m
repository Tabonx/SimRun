// clock.m — the app's clock as scripts see it (native.clock, used by js/clock.js): determinism.dylib's, when the app was
// launched with a clock of its own (docs/determinism.md), else the Mac's.
#include <dlfcn.h>
#include "platform.h"
#import "script.h"

typedef struct {
  double (*now)(void);
  double (*rate)(void);
  void (*setRate)(double);
  void (*setDate)(double, BOOL);
  void (*jump)(double);
  void (*after)(double, dispatch_block_t);
  void (*afterReal)(double, dispatch_block_t);
  BOOL (*skipsWaits)(void);
  void (*whenAtRest)(dispatch_block_t);
  void (*settle)(void);
  uint64_t (*real)(void);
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
    clock.afterReal = dlsym(RTLD_DEFAULT, "SRClockAfterReal");
    clock.skipsWaits = dlsym(RTLD_DEFAULT, "SRClockSkipsWaits");
    clock.whenAtRest = dlsym(RTLD_DEFAULT, "SRClockWhenAtRest");
    clock.settle = dlsym(RTLD_DEFAULT, "SRClockSettle");
    clock.real = dlsym(RTLD_DEFAULT, "SRClockRealNanoseconds");
    clock.timers = dlsym(RTLD_DEFAULT, "SRClockTimers");
  });
  return clock.now ? &clock : NULL;
}

void SRScriptAfter(double ms, dispatch_block_t block) {
  const SRClock *clock = Clock();
  if (clock && clock->skipsWaits()) {   // it passes faster while scripts wait
    clock->after(MAX(ms, 0) / 1e3, block);
    return;
  }
  SRRunOnMain(ms, block);
}
void SRScriptAfterReal(double ms, dispatch_block_t block) {
  if (Clock()) {
    Clock()->afterReal(ms / 1e3, block);
  } else {
    SRScriptAfter(ms, block);
  }
}
BOOL SRScriptClockKeepsPace(void) {
  return !Clock() || Clock()->rate() == 1;
}
void SRScriptWhenAtRest(dispatch_block_t block) {
  if (Clock()) {
    Clock()->whenAtRest(block);
  } else {
    block();
  }
}

void SRScriptSettle(void) {
  if (Clock()) {
    Clock()->settle();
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
    // real(): ms by the Mac's; waitReal(ms, fn): calls fn once they have passed, in which the app's clock doesn't jump
    clock[@"real"] = ^double(void) {
      return Clock()->real() / 1e6;
    };
    clock[@"waitReal"] = ^(double ms, JSValue *fn) {
      SRScriptAfterReal(ms, SRInScript(^{
        [fn callWithArguments:@[]];
      }));
    };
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
    clock[@"timers"] = ^JSValue *(double ms) {
      return SRToJS(Clock()->timers(ms / 1e3));
    };
  }
  native[@"clock"] = clock;
}
