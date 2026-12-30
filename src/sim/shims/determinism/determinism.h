// determinism.h — determinism.dylib, which SkyRoom inserts into an app launched with a clock or a random seed of its own
// (docs/determinism.md). app.dylib looks these functions up when it runs: they are there only in such an app.
#pragma once
#import <Foundation/Foundation.h>

#define SR_EXPORT extern __attribute__((visibility("default")))

// The app's time in seconds since 1970, as its Date() gives it.
SR_EXPORT double SRClockNow(void);
// How fast the app's time passes: 1 as the Mac's, 0 for a manual clock, which passes only while a script waits.
SR_EXPORT double SRClockRate(void);
SR_EXPORT void SRClockSetRate(double rate);
// Moves the app's Date() to `date`; its timers don't notice. With `hold` it stays there while they go on.
SR_EXPORT void SRClockSetDate(double date, BOOL hold);
// The app's time jumps by `seconds`: what was due meanwhile fires once, now.
SR_EXPORT void SRClockJump(double seconds);
// Calls `block` on the main queue once `seconds` of the app's time have passed. This is what makes a manual clock run.
SR_EXPORT void SRClockAfter(double seconds, dispatch_block_t block);
// The same by the Mac's clock, for what comes from outside the app. It doesn't make a manual clock run.
SR_EXPORT void SRClockAfterReal(double seconds, dispatch_block_t block);
// Whether time passes faster while someone waits in SRClockAfter: on a manual clock, and on one that jumps.
SR_EXPORT BOOL SRClockSkipsWaits(void);
// On a clock that jumps: this process always waits, as one that runs tests does.
SR_EXPORT void SRClockAlwaysSkip(void);
// Something is on its way from outside the app until the block is called, or for `patience` real seconds: no time is skipped.
SR_EXPORT dispatch_block_t SRClockHold(const char *what, double patience);
// On a clock that jumps: another process works for this one, so it has to be at rest too, until it exits or `on` is NO.
SR_EXPORT void SRClockWatch(pid_t pid, BOOL on);
// On a manual clock calls `block` on the main queue once the app is launched and at rest: a script that looked at it
// earlier, or a screenshot taken, would find it in a different state each time. Else calls it at once.
SR_EXPORT void SRClockWhenAtRest(dispatch_block_t block);
// On a manual clock waits, without letting time pass, until the app's other threads are at rest; for the main thread.
SR_EXPORT void SRClockSettle(void);
// The app's timers that are due within `seconds`, soonest first: { in, repeats, owner }.
SR_EXPORT NSArray<NSDictionary *> *SRClockTimers(double seconds);
// Asked before each step of a manual clock: while it says how much is on its way, the clock waits.
SR_EXPORT void SRClockAddProbe(const char *what, int (*pending)(void));
// The Mac's clock (CLOCK_UPTIME_RAW), for timing in real time.
SR_EXPORT uint64_t SRClockRealNanoseconds(void);
