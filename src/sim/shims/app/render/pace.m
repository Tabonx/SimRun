// pace.m — fewer frames while nobody watches. CoreAnimation draws each frame in a block it puts on the display thread's run
// loop (CA::WindowServer::Server::timer_callback), showing whatever has changed by then. So the block can wait, and one
// waiting stands for those that would follow it. The app doesn't notice: its animations and display links have their own time.
#include "pace.h"
#import "clock.h"
#include "protocol.h"
#include <mach/mach_time.h>
#include <os/lock.h>
#include <stdatomic.h>

typedef struct {
  void *isa;
  int flags, reserved;
  void *invoke;
} Block;

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static void *gHeld;   // the code of the block that waits
static CFRunLoopRef gHeldLoop;   // and the display it draws
static dispatch_block_t gDraw;   // puts it on the run loop after all

static int gDue;      // frames that aren't drawn yet
static uint64_t gSince;   // when the first of them was asked for, or the last one drawn

static _Atomic(NextFrame) gNextFrame;
static _Atomic(DrawsOn) gDrawsOn;
void SRRenderPace(NextFrame next, DrawsOn drawsOn) {
  atomic_store(&gNextFrame, next);
  atomic_store(&gDrawsOn, drawsOn);
}
static void count_due(int change) {
  os_unfair_lock_lock(&gLock);
  if (!gDue || change < 0) {
    gSince = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
  }
  gDue += change;
  os_unfair_lock_unlock(&gLock);
}
BOOL SRRenderIsLate(void) {
  os_unfair_lock_lock(&gLock);
  BOOL late = gDue && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - gSince > (SR_UNWATCHED_INTERVAL + 10) * NSEC_PER_MSEC;
  os_unfair_lock_unlock(&gLock);
  return late;
}
static BOOL is_due(CFRunLoopRef loop) {
  NextFrame next = atomic_load(&gNextFrame);
  return !next || next(loop) <= mach_absolute_time();
}

BOOL SRRenderDrawHeld(void) {
  os_unfair_lock_lock(&gLock);
  dispatch_block_t draw = gDraw;
  gDraw = nil;
  os_unfair_lock_unlock(&gLock);
  if (draw) {
    draw();
  }
  return draw != nil;
}
static void draw_when_due(CFRunLoopRef loop) {
  if (is_due(loop)) {
    SRRenderDrawHeld();
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    draw_when_due(loop);   // looks again: someone may watch now
  });
}

static void perform_block(CFRunLoopRef loop, CFTypeRef mode, dispatch_block_t block) {
  void *code = ((__bridge Block *)block)->invoke;
  os_unfair_lock_lock(&gLock);
  BOOL covered = gHeld == code && gHeldLoop == loop, hold = !gHeld && !is_due(loop);
  if (hold) {
    gHeld = code;
    gHeldLoop = loop;
  }
  os_unfair_lock_unlock(&gLock);
  DrawsOn drawsOn = atomic_load(&gDrawsOn);
  if (!covered && drawsOn && drawsOn(loop)) {
    // What the thread waits for while it draws, a lock or the compiler of shaders, shows nowhere: the clock would go on.
    dispatch_block_t draw = block, drawn = hold ? ^{} : SRHoldClock("a frame", 10);
    block = ^{
      draw();
      count_due(-1);
      drawn();
    };
    count_due(1);
  }
  if (hold) {
    os_unfair_lock_lock(&gLock);
    gDraw = ^{
      CFRunLoopPerformBlock(loop, mode, ^{
        os_unfair_lock_lock(&gLock);
        gHeld = NULL;
        os_unfair_lock_unlock(&gLock);
        block();
      });
      CFRunLoopWakeUp(loop);
    };
    os_unfair_lock_unlock(&gLock);
    draw_when_due(loop);
  } else if (!covered) {
    CFRunLoopPerformBlock(loop, mode, block);
  }
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  void *n, *o;
} interposers[] = {
  { (void *)perform_block, (void *)CFRunLoopPerformBlock },
};
