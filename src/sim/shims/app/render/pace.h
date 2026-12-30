// pace.h — fewer frames while nobody watches (pace.m).
#pragma once
#import "app.h"

// SkyRoomFBNextFrame (simfb.h).
typedef uint64_t (*NextFrame)(CFRunLoopRef display);
SR_HIDDEN void SRRenderPace(NextFrame next);
