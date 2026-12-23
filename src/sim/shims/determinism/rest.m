// rest.m — whether the app is at rest (internal.h): all its threads wait, and so does nothing that answers from outside:
// the network, the GPU, a daemon. Then what it does next depends on the clock alone, and a manual clock may go on.
#import "internal.h"
#import <Metal/Metal.h>
#include <objc/runtime.h>
#include <os/lock.h>
#include <unistd.h>
#include <xpc/xpc.h>

// ---------------------------------------------------------------- what is on its way
typedef struct {
  uint64_t id, until;   // until: real time after which nobody waits for it any more
  const char *what;
} Hold;
static Hold gHolds[1024];
static int gHoldCount;
static uint64_t gHoldID;
static os_unfair_lock gHoldLock = OS_UNFAIR_LOCK_INIT;

static uint64_t Begin(const char *what, double patience) {
  uint64_t until = SRRealNow() + SRTicks(patience * 1e9), ident = 0;
  os_unfair_lock_lock(&gHoldLock);
  if (gHoldCount < (int)(sizeof gHolds / sizeof *gHolds)) {
    ident = ++gHoldID;
    gHolds[gHoldCount++] = (Hold){ ident, until, what };
  }
  os_unfair_lock_unlock(&gHoldLock);
  return ident;
}
static void End(uint64_t ident) {
  os_unfair_lock_lock(&gHoldLock);
  for (int i = 0; i < gHoldCount; i++) {
    if (gHolds[i].id == ident) {
      gHolds[i] = gHolds[--gHoldCount];
      break;
    }
  }
  os_unfair_lock_unlock(&gHoldLock);
}
static struct {
  const char *what;
  int (*pending)(void);
} gProbes[8];
static int gProbeCount;
void SRClockAddProbe(const char *what, int (*pending)(void)) {   // from app.dylib's constructor: before any step
  if (gProbeCount < (int)(sizeof gProbes / sizeof *gProbes)) {
    gProbes[gProbeCount].what = what;
    gProbes[gProbeCount++].pending = pending;
  }
}
static const char *Pending(void) {
  for (int i = 0; i < gProbeCount; i++) {
    if (gProbes[i].pending()) {
      return gProbes[i].what;
    }
  }
  uint64_t now = SRRealNow();
  const char *what = NULL;
  os_unfair_lock_lock(&gHoldLock);
  for (int i = 0; i < gHoldCount && !what; i++) {
    what = gHolds[i].until > now ? gHolds[i].what : NULL;
  }
  os_unfair_lock_unlock(&gHoldLock);
  return what;
}

dispatch_block_t SRClockHold(const char *what, double patience) {
  uint64_t ident = Begin(what, patience);
  return ^{
    End(ident);
  };
}

// A daemon's answer. One that takes longer than this is no answer but an event the app waits for.
static const double kReplyPatience = 1;
static void SendWithReply(xpc_connection_t c, xpc_object_t message, dispatch_queue_t queue, xpc_handler_t handler) {
  if (!gClockOn) {
    xpc_connection_send_message_with_reply(c, message, queue, handler);
    return;
  }
  uint64_t ident = Begin("a daemon", kReplyPatience);
  xpc_connection_send_message_with_reply(c, message, queue, ^(xpc_object_t reply) {
    handler(reply);
    End(ident);
  });
}
__attribute__((ns_returns_retained)) static xpc_object_t SendWithReplySync(xpc_connection_t c, xpc_object_t message) {
  uint64_t ident = gClockOn ? Begin("a daemon", kReplyPatience) : 0;
  xpc_object_t reply = xpc_connection_send_message_with_reply_sync(c, message);
  if (ident) {
    End(ident);
  }
  return reply;
}
// The same on the Mach level (MIG calls, launchd lookups): a message sent and its answer awaited in one call.
extern mach_msg_return_t mach_msg2_internal(void *data, uint64_t options, uint64_t bitsAndSize, uint64_t ports,
                                            uint64_t voucherAndID, uint64_t countAndReceiveName, uint64_t sizeAndPriority, uint64_t timeout);
static bool IsCall(uint64_t options) {
  return gClockOn && (options & (MACH_SEND_MSG | MACH_RCV_MSG)) == (MACH_SEND_MSG | MACH_RCV_MSG);
}
static mach_msg_return_t MachMsg(mach_msg_header_t *m, mach_msg_option_t options, mach_msg_size_t size, mach_msg_size_t limit,
                                 mach_port_name_t port, mach_msg_timeout_t timeout, mach_port_name_t notify) {
  uint64_t ident = IsCall(options) ? Begin("a Mach call", kReplyPatience) : 0;
  mach_msg_return_t r = mach_msg(m, options, size, limit, port, timeout, notify);
  if (ident) {
    End(ident);
  }
  return r;
}
static mach_msg_return_t MachMsg2(void *data, uint64_t options, uint64_t bitsAndSize, uint64_t ports, uint64_t voucherAndID,
                                  uint64_t countAndReceiveName, uint64_t sizeAndPriority, uint64_t timeout) {
  uint64_t ident = IsCall(options) ? Begin("a Mach call", kReplyPatience) : 0;
  mach_msg_return_t r = mach_msg2_internal(data, options, bitsAndSize, ports, voucherAndID, countAndReceiveName, sizeAndPriority, timeout);
  if (ident) {
    End(ident);
  }
  return r;
}

SR_INTERPOSERS interposers[] = {
  SR_INTERPOSE(MachMsg, mach_msg),
  SR_INTERPOSE(MachMsg2, mach_msg2_internal),
  SR_INTERPOSE(SendWithReply, xpc_connection_send_message_with_reply),
  SR_INTERPOSE(SendWithReplySync, xpc_connection_send_message_with_reply_sync),
};

// The GPU's work, from -commit until its completion handlers have run.
static void WatchGPU(void) {
  id<MTLCommandQueue> queue = [MTLCreateSystemDefaultDevice() newCommandQueue];
  Class class;
  @autoreleasepool {
    class = [[queue commandBuffer] class];
  }
  VLOG("the GPU's command buffers are of class %s", class_getName(class));
  Method m = class_getInstanceMethod(class, @selector(commit));
  if (!m) {
    VLOG("they have no -commit: a manual clock won't wait for the GPU");
    return;
  }
  void (*commit)(id, SEL) = (void *)method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^(id<MTLCommandBuffer> buffer) {
    uint64_t ident = Begin("the GPU", 2);
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> b) {
      End(ident);
    }];
    commit(buffer, @selector(commit));
  }));
}

// ---------------------------------------------------------------- threads
// How many threads run or could, but for this one; and the CPU time they have all used, which tells of one that ran in
// between two looks.
static int RunningThreads(uint64_t *cpu) {
  thread_act_array_t threads;
  mach_msg_type_number_t n;
  if (task_threads(mach_task_self(), &threads, &n) != KERN_SUCCESS) {
    return 0;
  }
  thread_t me = mach_thread_self();
  int running = 0;
  *cpu = n;
  for (mach_msg_type_number_t i = 0; i < n; i++) {
    thread_extended_info_data_t info;
    mach_msg_type_number_t count = THREAD_EXTENDED_INFO_COUNT;
    if (threads[i] != me && thread_info(threads[i], THREAD_EXTENDED_INFO, (thread_info_t)&info, &count) == KERN_SUCCESS) {
      running += info.pth_run_state != TH_STATE_WAITING && info.pth_run_state != TH_STATE_STOPPED;
      *cpu += info.pth_user_time + info.pth_system_time;
    }
    mach_port_deallocate(mach_task_self(), threads[i]);
  }
  mach_port_deallocate(mach_task_self(), me);
  vm_deallocate(mach_task_self(), (vm_address_t)threads, n * sizeof *threads);
  return running;
}

// Work that waits in a queue for a thread the kernel has yet to make shows in no thread. Each of dispatch's own queues
// starts its work in turn, so once a block has gone through all of them, whatever was there before it has started too.
static void PassQueues(void) {
  static const qos_class_t classes[] = { QOS_CLASS_USER_INTERACTIVE, QOS_CLASS_USER_INITIATED, QOS_CLASS_DEFAULT, QOS_CLASS_UTILITY,
                                         QOS_CLASS_BACKGROUND };
  static const uintptr_t kinds[] = { 0, 2 /* overcommit */, 4 /* cooperative: Swift's */ };
  dispatch_group_t group = dispatch_group_create();
  for (size_t i = 0; i < sizeof classes / sizeof *classes; i++) {
    for (size_t k = 0; k < sizeof kinds / sizeof *kinds; k++) {
      dispatch_queue_t queue = dispatch_get_global_queue(classes[i], kinds[k]);
      if (queue) {
        dispatch_group_async(group, queue, ^{});
      }
    }
  }
  dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
}

// At most this long (s): an app that computes or polls without end doesn't come to rest. One that didn't the last time
// gets less.
static const double kMostPatience = 10, kLeastPatience = 0.2;
bool SRWaitForRest(void) {
  static uint64_t rested;   // the CPU time used when it last was
  static bool restless;
  double patience = restless ? kLeastPatience : kMostPatience;
  uint64_t give = SRRealNow() + SRTicks(patience * 1e9), last = 0;
  int quiet = 0;
  bool moved = false, passed = false;
  while (quiet < 3) {
    uint64_t cpu;
    const char *pending = Pending();
    int running = pending ? 1 : RunningThreads(&cpu);
    if (!moved && (running || cpu != rested)) {
      moved = true;
    }
    if (running || (quiet && cpu != last)) {
      quiet = 0;
      passed = passed && !running;   // the threads that let the block pass may still be settling
    }
    if (!running) {
      quiet++;
      last = cpu;
    }
    if (quiet == 3 && moved && !passed) {
      PassQueues();
      passed = true;
      quiet = 0;
    }
    restless = quiet < 3 && SRRealNow() > give;
    if (restless) {
      VLOG("not at rest after %g s (%s): going on", patience, pending ?: "busy threads");
      break;
    }
    if (quiet < 3) {
      usleep(quiet ? 60 : 100);
    }
  }
  rested = last;
  return moved;
}

void SRRestStart(void) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    WatchGPU();
  });
}
