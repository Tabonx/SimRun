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
