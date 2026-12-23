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
typedef enum { SRImageOther, SRImageOutside, SRImageScripts, SRImageApp } SRImageKind;
SR_HIDDEN void SRImagesStart(void);
SR_HIDDEN SRImageKind SRImageOf(const void *address);

// clock.m. Times are mach_absolute_time ticks: "real" ones are the kernel's, "virtual" ones the app's.
SR_HIDDEN extern bool gClockOn;
SR_HIDDEN void SRClockStart(void);
SR_HIDDEN uint64_t SRRealNow(void);
SR_HIDDEN uint64_t SRVirtualNow(void);
SR_HIDDEN uint64_t SRVirtualContinuousOffset(void);   // mach_continuous_time - mach_absolute_time
SR_HIDDEN int64_t SRVirtualWallNow(void);             // ns since 1970, passing even while Date() is held
SR_HIDDEN uint64_t SRRealFor(uint64_t virtualTime);   // UINT64_MAX on a manual clock
SR_HIDDEN void SRVirtualSet(uint64_t virtualTime);    // a manual clock's step
SR_HIDDEN bool SRDateIsVirtual(const void *caller);   // whether that caller is given the app's date
SR_HIDDEN uint64_t SRTicks(double ns);
SR_HIDDEN double SRNanoseconds(uint64_t ticks);

// timers.m: the app's timers, all waiting here for the virtual clock instead of in the kernel for the real one.
SR_HIDDEN void SRTimersStart(void);
SR_HIDDEN void SRTimersClockChanged(void);

// rest.m: whether the app is at rest: nothing in it runs, and nothing it asked for is on its way.
SR_HIDDEN void SRRestStart(void);
SR_HIDDEN bool SRWaitForRest(void);   // whether it did anything since the last time
SR_HIDDEN bool SRIsScriptHelper(const char *thread);   // one of JavaScriptCore's own threads, by its name
// Something is on its way until the block is called, or for `patience` seconds.
SR_HIDDEN dispatch_block_t SRClockHold(const char *what, double patience);

// random.m
SR_HIDDEN void SRRandomStart(void);
