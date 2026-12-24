// pace.m — fewer frames while nobody watches. CoreAnimation draws each frame in a block it puts on the display thread's run
// loop (CA::WindowServer::Server::timer_callback), showing whatever has changed by then. So the block can wait, and one
// waiting stands for those that would follow it. The app doesn't notice: its animations and display links have their own time.
#include "pace.h"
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

static _Atomic(NextFrame) gNextFrame;
void SRRenderPace(NextFrame next) {
  atomic_store(&gNextFrame, next);
}
static BOOL is_due(CFRunLoopRef loop) {
  NextFrame next = atomic_load(&gNextFrame);
  return !next || next(loop) <= mach_absolute_time();
}

static void draw_when_due(CFRunLoopRef loop, CFTypeRef mode, dispatch_block_t draw) {
  if (!is_due(loop)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
      draw_when_due(loop, mode, draw);   // looks again: someone may watch now
    });
    return;
  }
  CFRunLoopPerformBlock(loop, mode, ^{
    os_unfair_lock_lock(&gLock);
    gHeld = NULL;
    os_unfair_lock_unlock(&gLock);
    draw();
  });
  CFRunLoopWakeUp(loop);
}

static void perform_block(CFRunLoopRef loop, CFTypeRef mode, dispatch_block_t block) {
  void *code = ((__bridge Block *)block)->invoke;
  os_unfair_lock_lock(&gLock);
  BOOL covered = gHeld == code, hold = !gHeld && !is_due(loop);
  if (hold) {
    gHeld = code;
  }
  os_unfair_lock_unlock(&gLock);
  if (hold) {
    draw_when_due(loop, mode, [block copy]);
  } else if (!covered) {
    CFRunLoopPerformBlock(loop, mode, block);
  }
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  void *n, *o;
} interposers[] = {
  { (void *)perform_block, (void *)CFRunLoopPerformBlock },
};
