// internal.h — what the hid module's files share. Main thread, but for SRHIDOnMain.
#pragma once
#import <UIKit/UIKit.h>
#include "common.h"
#include "hid.h"

SR_HIDDEN extern BOOL gHIDVerbose;
#define LOG(fmt, ...) fprintf(stderr, "[hid] " fmt "\n", ##__VA_ARGS__)
#define VLOG(fmt, ...) \
  do { \
    if (gHIDVerbose) { \
      LOG(fmt, ##__VA_ARGS__); \
    } \
  } while (0)

typedef struct __IOHIDEvent *IOHIDEventRef;
extern void IOHIDEventSetSenderID(IOHIDEventRef, uint64_t senderID);

@interface NSObject (SRHIDEvents)
- (void)_enqueueHIDEvent:(IOHIDEventRef)e;
- (uint32_t)_contextId;
@end

SR_HIDDEN void SRHIDOnMain(dispatch_block_t b);

// touches.m
#define SRHID_MAX_FINGERS (2 * SRHID_SYSTEM_FINGER)
typedef struct {
  bool down, detached;
  float x, y;
  uint32_t identity, ctx;
  bool shell;   // the touch is SpringBoard's
} SRFinger;
SR_HIDDEN extern SRFinger gFingers[SRHID_MAX_FINGERS];
SR_HIDDEN extern NSMutableArray<dispatch_block_t> *gHeldTouches;   // what waits for a touch, nil if nothing does
SR_HIDDEN void SRHIDTouchFingerMain(int finger, int phase, float x, float y);
SR_HIDDEN void SRHIDTouchFingerAt(int finger, int phase, float x, float y, uint64_t ts);
SR_HIDDEN void SRHIDTouchesStart(void);

// keys.m
SR_HIDDEN void SRHIDKeysStart(void);
