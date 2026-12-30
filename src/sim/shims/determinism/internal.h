// internal.h — what determinism.dylib's parts share.
#pragma once
#import "determinism.h"
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdbool.h>
#include <time.h>

#define SR_HIDDEN __attribute__((visibility("hidden")))
#define SR_CALLER __builtin_return_address(0)
#define SR_INTERPOSE(replacement, original) { (const void *)replacement, (const void *)original }
#define SR_INTERPOSERS __attribute__((used, section("__DATA,__interpose"))) static struct { const void *replacement, *original; }

SR_HIDDEN extern int gDTVerbose;
#define VLOG(fmt, ...) \
  do { \
    if (gDTVerbose) { \
      fprintf(stderr, "[determinism] " fmt "\n", ##__VA_ARGS__); \
    } \
  } while (0)

// images.m: who is asking. What talks to the world outside the app (the network and TLS, audio, logging, dispatch's own
// kernel timers) keeps real time and real randomness. JavaScriptCore has the app's Date() but times itself, its garbage
// collector for one, in real time.
// SkyRoom's app.dylib lives in the app's time, but waits for the world outside.
typedef enum { SRImageOther, SRImageOutside, SRImageScripts, SRImageSkyRoom, SRImageApp } SRImageKind;
SR_HIDDEN void SRImagesStart(void);
SR_HIDDEN SRImageKind SRImageOf(const void *address);

// clock.m. Times are mach_absolute_time ticks: "real" ones are the kernel's, "virtual" ones the app's.
SR_HIDDEN extern bool gClockOn;
SR_HIDDEN void SRClockStart(void);
SR_HIDDEN uint64_t SRRealNow(void);
SR_HIDDEN uint64_t SRVirtualNow(void);
SR_HIDDEN uint64_t SRVirtualContinuousOffset(void);   // mach_continuous_time - mach_absolute_time
SR_HIDDEN int64_t SRVirtualWallNow(void);             // ns since 1970, passing even while Date() is held
SR_HIDDEN double SRRealUntil(uint64_t virtualTime);   // real ns from now, 0 once it has come; infinite on a manual clock
SR_HIDDEN uint64_t SRBaseFor(uint64_t virtualTime);   // at rate 1: that time on the clock that processes share (jump.m)
SR_HIDDEN void SRVirtualSet(uint64_t virtualTime);    // a manual clock's step
SR_HIDDEN bool SRDateIsVirtual(const void *caller);   // whether that caller is given the app's date
SR_HIDDEN uint64_t SRTicks(double ns);
SR_HIDDEN double SRNanoseconds(uint64_t ticks);

// jump.m: a clock that runs as the Mac's and jumps ahead whenever nobody would do anything but wait. Processes that work
// together, a UI test's runner and its app, share one.
SR_HIDDEN extern bool gJumps;
SR_HIDDEN void SRJumpStart(void);
SR_HIDDEN uint64_t SRJumped(void);                    // ticks the clock is ahead of the Mac's
SR_HIDDEN void SRJumpNext(uint64_t due);              // when this process's next timer is due; UINT64_MAX: it has none
SR_HIDDEN void SRJumpRing(void);                      // wakes SRJumpWait
SR_HIDDEN uint32_t SRJumpBell(void);
SR_HIDDEN void SRJumpWait(uint32_t bell, double ns);  // until it rings, unless it has since SRJumpBell gave `bell`
SR_HIDDEN bool SRJump(void);                          // to the next timer of any process, if all are at rest

// timers.m: the app's timers, all waiting here for the virtual clock instead of in the kernel for the real one.
SR_HIDDEN void SRTimersStart(void);
SR_HIDDEN void SRTimersClockChanged(void);

// rest.m: whether the app is at rest: nothing in it runs, and nothing it asked for is on its way.
SR_HIDDEN void SRRestStart(void);
SR_HIDDEN bool SRWaitForRest(void);   // whether it did anything since the last time
SR_HIDDEN extern _Atomic uint64_t *gHolds;   // what is on its way: the real time each is given up, 0 for none
SR_HIDDEN extern const int kHolds;
SR_HIDDEN const char *SRHoldName(int i);
SR_HIDDEN bool SRIsScriptHelper(const char *thread);   // one of JavaScriptCore's own threads, by its name

// random.m
SR_HIDDEN void SRRandomStart(void);
