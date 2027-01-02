// pace.h — fewer frames while nobody watches (pace.m).
#pragma once
#import "app.h"

// SkyRoomFBNextFrame (simfb.h).
typedef uint64_t (*NextFrame)(CFRunLoopRef display);
// SkyRoomFBDrawsOn
typedef bool (*DrawsOn)(CFRunLoopRef loop);
SR_HIDDEN void SRRenderPace(NextFrame next, DrawsOn drawsOn);
// A frame should have been there by now, but is still being drawn: what the screen shows is old.
SR_HIDDEN BOOL SRRenderIsLate(void);
// Draws the frame that waits, if one does.
SR_HIDDEN BOOL SRRenderDrawHeld(void);
// Draws the screen as it is now: a clock that stands still from now on brings no other frame.
SR_HIDDEN void SRRenderDraw(void);
// Someone watches from now on (SkyRoomFBWatched).
SR_HIDDEN void SRRenderWatched(void);
