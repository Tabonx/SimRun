// recorder.h — films an app: every frame it presents, at the time it did by its own clock, or the windows of a macOS app
// (docs/macos.md), as a video, and as a sheet of stills for those who can't play one (`skyroom eval --video`,
// docs/determinism.md#motion). Main thread.
#pragma once
#import <Foundation/Foundation.h>

@class SRSession;

@interface SRRecorder : NSObject
// Starts filming into `video` and `sheet` (paths, either may be nil), replacing files that are there; nil and why if
// they can't be written.
- (instancetype)initWithSession:(SRSession *)session video:(NSString *)video sheet:(NSString *)sheet error:(NSString **)error;
// Where a script has just put a finger or the mouse (protocol.h, SR_SCRIPT_POINTER), which only the film shows. Any thread.
- (void)pointer:(NSString *)where;
// Ends the film and calls `done` on any thread once it is written: { video?, sheet?, frames, seconds, warning? } or { error }.
// It starts with the first change on screen or the first touch and ends with the last.
- (void)stop:(void (^)(NSDictionary *recording))done;
@end
