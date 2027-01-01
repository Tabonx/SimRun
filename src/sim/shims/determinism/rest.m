// rest.m — whether the app is at rest (internal.h): all its threads wait, and so does nothing that answers from outside:
// the network, the GPU, a daemon. Then what it does next depends on the clock alone, and a manual clock may go on.
#import "internal.h"
#import "../../common/hook.h"
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>
#include <xpc/xpc.h>

// ---------------------------------------------------------------- what is on its way
static const char *gHoldNames[256];   // what each of gHolds is
const char *SRHoldName(int i) {
  return gHoldNames[i] ?: "?";
}
static uint64_t Begin(const char *what, double patience) {   // a time, which End takes: hardly two are the same
  uint64_t now = SRRealNow(), until = now + SRTicks(patience * 1e9);
  for (int i = 0; i < kHolds; i++) {
    uint64_t there = atomic_load_explicit(&gHolds[i], memory_order_relaxed);
    if (there <= now && atomic_compare_exchange_strong(&gHolds[i], &there, until)) {
      gHoldNames[i] = what;
      return until;
    }
  }
  return 0;
}
static void End(uint64_t until) {
  for (int i = 0; until && i < kHolds; i++) {
    uint64_t there = until;
    if (atomic_compare_exchange_strong(&gHolds[i], &there, 0)) {
      return;
    }
  }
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
static atomic_bool gSettling;   // the main thread waits for the others: SRClockSettle
static thread_t gClockThread;
static const char *Pending(void) {
  if (atomic_load(&gSettling) && !pthread_main_np()) {
    return "the main thread";
  }
  for (int i = 0; i < gProbeCount; i++) {
    if (gProbes[i].pending()) {
      return gProbes[i].what;
    }
  }
  uint64_t now = SRRealNow();
  for (int i = 0; i < kHolds; i++) {
    if (atomic_load(&gHolds[i]) > now) {
      return SRHoldName(i);
    }
  }
  return NULL;
}

dispatch_block_t SRClockHold(const char *what, double patience) {
  uint64_t ident = Begin(what, patience);
  return ^{
    End(ident);
  };
}

// A daemon's answer. One that takes longer than this is no answer but an event the app waits for. On a clock that jumps, giving
// up too early has the app miss its timeouts, and daemons of a new profile take seconds on a busy Mac.
#define kReplyPatience (gJumps ? 30 : 2)
static double Patience(xpc_object_t message) {   // tccd may answer this only once the user has
  const char *function = xpc_get_type(message) == XPC_TYPE_DICTIONARY ? xpc_dictionary_get_string(message, "function") : NULL;
  return function && !strcmp(function, "TCCAccessRequest") ? 2 : kReplyPatience;
}
static void SendWithReply(xpc_connection_t c, xpc_object_t message, dispatch_queue_t queue, xpc_handler_t handler) {
  if (!gClockOn) {
    xpc_connection_send_message_with_reply(c, message, queue, handler);
    return;
  }
  uint64_t ident = Begin("a daemon", Patience(message));
  xpc_connection_send_message_with_reply(c, message, queue, ^(xpc_object_t reply) {
    handler(reply);
    End(ident);
  });
}
__attribute__((ns_returns_retained)) static xpc_object_t SendWithReplySync(xpc_connection_t c, xpc_object_t message) {
  uint64_t ident = gClockOn ? Begin("a daemon", Patience(message)) : 0;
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
// What the main thread commits to CoreAnimation goes to its render server, a thread of ours, which draws several commits as
// one frame or as two, depending on how fast they follow. So each is let sink in.
static void AfterSend(uint64_t options, const void *caller) {
  static const void *quartz;
  if (SRClockRate() != 0 || !gClockOn || !(options & MACH_SEND_MSG) || !pthread_main_np()) {
    return;
  }
  Dl_info i;
  if (!quartz) {
    const void *f = dlsym(RTLD_DEFAULT, "CACurrentMediaTime");
    quartz = f && dladdr(f, &i) ? i.dli_fbase : NULL;
  }
  if (quartz && dladdr(caller, &i) && i.dli_fbase == quartz) {
    SRClockSettle();
  }
}
// CoreAnimation's render server may wait for a lock before it asks for a frame (app/render/pace.m), which shows nowhere. So
// from a message on, the next refresh of the display among them, it is at work until it receives again.
static _Thread_local uint64_t gServing;
static bool Receives(uint64_t options) {
  return gClockOn && (options & (MACH_SEND_MSG | MACH_RCV_MSG)) == MACH_RCV_MSG;
}
static void BeforeReceive(uint64_t options) {
  if (gServing && Receives(options)) {
    End(gServing);
    gServing = 0;
  }
}
static void AfterReceive(uint64_t options, mach_msg_return_t r) {
  char name[64] = "";
  if (Receives(options) && r == KERN_SUCCESS && SRClockSkipsWaits() && !pthread_getname_np(pthread_self(), name, sizeof name) &&
      !strcmp(name, "com.apple.coreanimation.render-server")) {
    gServing = Begin("the render server", 10);
  }
}
static mach_msg_return_t MachMsg(mach_msg_header_t *m, mach_msg_option_t options, mach_msg_size_t size, mach_msg_size_t limit,
                                 mach_port_name_t port, mach_msg_timeout_t timeout, mach_port_name_t notify) {
  uint64_t ident = IsCall(options) ? Begin("a Mach call", kReplyPatience) : 0;
  BeforeReceive(options);
  mach_msg_return_t r = mach_msg(m, options, size, limit, port, timeout, notify);
  if (ident) {
    End(ident);
  }
  AfterReceive(options, r);
  AfterSend(options, SR_CALLER);
  return r;
}
static mach_msg_return_t MachMsg2(void *data, uint64_t options, uint64_t bitsAndSize, uint64_t ports, uint64_t voucherAndID,
                                  uint64_t countAndReceiveName, uint64_t sizeAndPriority, uint64_t timeout) {
  uint64_t ident = IsCall(options) ? Begin("a Mach call", kReplyPatience) : 0;
  BeforeReceive(options);
  mach_msg_return_t r = mach_msg2_internal(data, options, bitsAndSize, ports, voucherAndID, countAndReceiveName, sizeAndPriority, timeout);
  if (ident) {
    End(ident);
  }
  AfterReceive(options, r);
  AfterSend(options, SR_CALLER);
  return r;
}

SR_INTERPOSERS interposers[] = {
  SR_INTERPOSE(MachMsg, mach_msg),
  SR_INTERPOSE(MachMsg2, mach_msg2_internal),
  SR_INTERPOSE(SendWithReply, xpc_connection_send_message_with_reply),
  SR_INTERPOSE(SendWithReplySync, xpc_connection_send_message_with_reply_sync),
};

// The GPU's work. On a manual clock -commit returns once it is done: else what its completion handlers do would race with
// what the thread does next. It may be waiting for work not committed yet, so not for longer than this (s).
static const double kGPUPatience = 0.05;
static void WatchGPU(void) {
  id<MTLCommandQueue> queue = [MTLCreateSystemDefaultDevice() newCommandQueue];
  Class class;
  @autoreleasepool {
    class = [[queue commandBuffer] class];
  }
  VLOG("the GPU's command buffers are of class %s", class_getName(class));
  Method m = SRMethod(class, @selector(commit), "v@:");
  if (!m) {
    return;
  }
  void (*commit)(id, SEL) = (void *)method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^(id<MTLCommandBuffer> buffer) {
    uint64_t ident = Begin("the GPU", 2);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [buffer addCompletedHandler:^(id<MTLCommandBuffer> b) {
      End(ident);
      dispatch_semaphore_signal(done);
    }];
    commit(buffer, @selector(commit));
    if (SRClockRate() == 0) {
      dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kGPUPatience * NSEC_PER_SEC)));
    }
  }));
  // CoreAnimation plans its next frames by how long the last ones took. On a manual clock they take no time.
  for (NSString *name in @[ @"GPUStartTime", @"GPUEndTime", @"kernelStartTime", @"kernelEndTime" ]) {
    Method time = SRMethod(class, NSSelectorFromString(name), "d@:");
    if (!time) {
      continue;
    }
    double (*real)(id, SEL) = (void *)method_getImplementation(time);
    method_setImplementation(time, imp_implementationWithBlock(^double(id<MTLCommandBuffer> buffer) {
      return SRClockRate() == 0 ? SRNanoseconds(SRVirtualNow()) / 1e9
                                : real(buffer, method_getName(time)) + (gJumps ? SRNanoseconds(SRJumped()) / 1e9 : 0);
    }));
  }
}

// ---------------------------------------------------------------- threads
// How many threads run or could, but for this one; and the CPU time they have all used, which tells of one that ran in
// between two looks.
// JavaScriptCore compiles and collects garbage behind the back of the script it runs, for as long as it likes. That
// matters only while the main thread waits for it, and not for a message as when it is idle.
extern pthread_t pthread_main_thread_np(void);
static bool MainThreadIdles(void) {
  static uintptr_t trap;
  static thread_t main;
  if (!trap) {
    main = pthread_mach_thread_np(pthread_main_thread_np());
    trap = (uintptr_t)dlsym(RTLD_DEFAULT, "mach_msg2_trap");
  }
  arm_thread_state64_t state;
  mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
  if (thread_get_state(main, ARM_THREAD_STATE64, (thread_state_t)&state, &count) != KERN_SUCCESS) {
    return false;
  }
  uintptr_t pc = (uintptr_t)arm_thread_state64_get_pc(state);
  return pc >= trap && pc < trap + 16;
}
bool SRIsScriptHelper(const char *name) {
  static const char *const names[] = { "JavaScriptCore libpas scavenger", "Heap Helper Thread", "JIT Worklist Helper Thread", "JSC " };
  for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
    if (!strncmp(name, names[i], strlen(names[i]))) {
      return true;
    }
  }
  return false;
}
// Whoever waits for a thread without a lock lends it no priority: one of a low class, such as the one that loads UIKit's
// accessibility, may get no processor for a minute on a busy Mac. Only a thread of dispatch takes what this lends, and gives it
// back when its work is done.
extern int _pthread_workqueue_override_start_direct(mach_port_t thread, unsigned long priority);
extern unsigned long _pthread_qos_class_encode(qos_class_t class, int relative, unsigned long flags);
enum { kDefaultPriority = 31 };
static void Lend(thread_t thread) {
  _pthread_workqueue_override_start_direct(thread, _pthread_qos_class_encode(QOS_CLASS_USER_INITIATED, 0, 0));
}
static char gRunner[128];   // the last thread found running, for the log
static int RunningThreads(uint64_t *cpu) {   // for the clock's thread or the main one, which don't wait for each other
  thread_act_array_t threads;
  mach_msg_type_number_t n;
  if (task_threads(mach_task_self(), &threads, &n) != KERN_SUCCESS) {
    return 0;
  }
  thread_t me = mach_thread_self();
  int running = 0;
  bool idle = MainThreadIdles();
  *cpu = n;
  for (mach_msg_type_number_t i = 0; i < n; i++) {
    thread_extended_info_data_t info;
    mach_msg_type_number_t count = THREAD_EXTENDED_INFO_COUNT;
    if (threads[i] != me && threads[i] != gClockThread && thread_info(threads[i], THREAD_EXTENDED_INFO, (thread_info_t)&info, &count) == KERN_SUCCESS) {
      bool helper = SRIsScriptHelper(info.pth_name);
      if (!(helper && idle) && info.pth_run_state != TH_STATE_WAITING && info.pth_run_state != TH_STATE_STOPPED) {
        running++;
        if (info.pth_curpri < kDefaultPriority) {
          Lend(threads[i]);
        }
        if (gDTVerbose) {
          snprintf(gRunner, sizeof gRunner, "\"%s\", priority %d, state %d", info.pth_name, info.pth_curpri, info.pth_run_state);
        }
      }
      *cpu += helper ? 0 : info.pth_user_time + info.pth_system_time;
    }
    mach_port_deallocate(mach_task_self(), threads[i]);
  }
  mach_port_deallocate(mach_task_self(), me);
  vm_deallocate(mach_task_self(), (vm_address_t)threads, n * sizeof *threads);
  return running;
}

// Work that waits in a queue for a thread the kernel has yet to make shows in no thread. Each of dispatch's own queues
// starts its work in turn, so once a block has gone through them, whatever was there before it has started too. A serial
// queue asks the kernel for a thread by itself, so one of ours goes along. Not those of the lowest classes: on a busy Mac
// they have to wait for all else.
static void PassQueues(void) {
  static const qos_class_t classes[] = { QOS_CLASS_USER_INTERACTIVE, QOS_CLASS_USER_INITIATED, QOS_CLASS_DEFAULT };
  static const uintptr_t kinds[] = { 0, 2 /* overcommit */, 4 /* cooperative: Swift's */ };
  static dispatch_queue_t serial[sizeof classes / sizeof *classes];
  dispatch_group_t group = dispatch_group_create();
  for (size_t i = 0; i < sizeof classes / sizeof *classes; i++) {
    if (!serial[i]) {
      serial[i] = dispatch_queue_create("com.tabonx.skyroom.clock", dispatch_queue_attr_make_with_qos_class(NULL, classes[i], 0));
    }
    dispatch_group_async(group, serial[i], ^{});
    for (size_t k = 0; k < sizeof kinds / sizeof *kinds; k++) {
      dispatch_queue_t queue = dispatch_get_global_queue(classes[i], kinds[k]);
      if (queue) {
        dispatch_group_async(group, queue, ^{});
      }
    }
  }
  dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
}

// An app that computes or polls without end doesn't come to rest: it is given this much CPU time (s) until then, and less
// if it didn't the last time. By the Mac's clock that can take long when others use it. Whatever happens, the wait ends.
static const double kMostWork = 15, kLeastWork = 1, kMostPatience = 60;
bool SRWaitForRest(void) {
  gClockThread = gClockThread ?: pthread_mach_thread_np(pthread_self());
  static uint64_t rested;   // the CPU time used when it last was
  static bool restless;
  double work = restless ? kLeastWork : kMostWork;
  uint64_t give = SRRealNow() + SRTicks(kMostPatience * 1e9), first = 0, last = 0;
  int quiet = 0;
  bool moved = false, passed = false;
  while (quiet < 3) {
    uint64_t cpu = 0;
    const char *pending = Pending();
    int running = pending ? 1 : RunningThreads(&cpu);
    first = first ?: cpu;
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
    restless = quiet < 3 && (SRRealNow() > give || (cpu > first && cpu - first > work * 1e9));
    if (restless) {
      VLOG("not at rest (%s): going on", pending ?: gRunner);
      break;
    }
    if (quiet < 3) {
      usleep(quiet ? 60 : 100);
    }
  }
  rested = last;
  return moved;
}

void SRClockSettle(void) {
  if (SRClockRate() != 0) {
    return;
  }
  atomic_store(&gSettling, true);
  uint64_t give = SRRealNow() + SRTicks(1e9), last = 0;
  for (int quiet = 0; quiet < 3 && SRRealNow() < give; usleep(60)) {
    uint64_t cpu = 0;
    bool still = !Pending() && !RunningThreads(&cpu) && (!quiet || cpu == last);
    quiet = still ? quiet + 1 : 0;
    last = cpu;
  }
  atomic_store(&gSettling, false);
}

void SRRestStart(void) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    WatchGPU();
  });
}
