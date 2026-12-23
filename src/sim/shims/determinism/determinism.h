// determinism.h — determinism.dylib, which SimRun inserts into an app launched with a clock or a random seed of its own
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
// Calls `block` on the main queue once the app has come to rest after its launch: on a manual clock, a script that
// started earlier would find it in a different state each time.
SR_EXPORT void SRClockWhenLaunched(dispatch_block_t block);
// The app's timers that are due within `seconds`, soonest first: { in, repeats, owner }.
SR_EXPORT NSArray<NSDictionary *> *SRClockTimers(double seconds);
// Work a manual clock waits for: call the block when it is done (after `patience` seconds the clock goes on without it).
SR_EXPORT dispatch_block_t SRClockHold(const char *what, double patience);
