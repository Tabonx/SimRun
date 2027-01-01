// clock.h — what other libraries tell determinism.dylib, which is loaded only when the app has a clock of its own.
#pragma once
#import <Foundation/Foundation.h>
#include <dlfcn.h>

// Something is on its way from outside the app until the block is called, or for `patience` real seconds: a clock that
// skips waits doesn't jump over it.
static inline dispatch_block_t SRHoldClock(const char *what, double patience) {
  static dispatch_block_t (*hold)(const char *, double);
  static dispatch_once_t once;   // in an app without that library the search goes through all that it has loaded
  dispatch_once(&once, ^{
    hold = dlsym(RTLD_DEFAULT, "SRClockHold");
  });
  return hold ? hold(what, patience) : ^{};
}
// Whether that process works for the app right now, so that a clock that jumps waits for it too.
static inline void SRWatchHelper(pid_t pid, BOOL on) {
  void (*watch)(pid_t, BOOL) = dlsym(RTLD_DEFAULT, "SRClockWatch");
  if (watch) {
    watch(pid, on);
  }
}
