// loading.m: see loading.h.
//
// macOS gives nobody the task port of an app, but a process may ask its parent to debug it. simbox does and becomes the app:
//   1. The kernel stops it at the first instruction of the Mac's dyld. We set a hardware breakpoint where that dyld
//      announces the dyld_sim it has mapped.
//   2. There we change dyld_sim, and send the process a signal that means nothing.
//   3. A debugger can only leave a process that is stopped by a signal, so we leave at that one.
#import "loading.h"
#import "device/environment.h"
#import "spawn.h"
#include "dyld.h"
#include <mach-o/dyld_images.h>
#include <signal.h>
#include <sys/ptrace.h>

#pragma pack(push, 4)
typedef struct {   // mach_exc.defs: mach_exception_raise
  mach_msg_header_t h;
  mach_msg_body_t b;
  mach_msg_port_descriptor_t thread, task;
  NDR_record_t ndr;
  exception_type_t exception;
  mach_msg_type_number_t codes;
  int64_t code[2];
  mach_msg_max_trailer_t t;
} sr_exception_msg_t;
typedef struct {
  mach_msg_header_t h;
  NDR_record_t ndr;
  kern_return_t result;
} sr_exception_reply_t;
#pragma pack(pop)

enum { kEnabled = 0x1e5 };   // a breakpoint control register: any address there, in user mode

// From the start of the Mac's dyld to where it announces a dyld_sim, whose address is the third argument; 0 if unknown.
static uint64_t ToAnnouncement(void) {
  static uint64_t distance;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    struct task_dyld_info info;
    mach_msg_type_number_t n = TASK_DYLD_INFO_COUNT;
    task_info(mach_task_self(), TASK_DYLD_INFO, (task_info_t)&info, &n);
    const struct mach_header_64 *dyld = (const void *)((const struct dyld_all_image_infos *)info.all_image_info_addr)->dyldImageLoadAddress;
    const char *start = DyldSymbol(dyld, "__dyld_start"), *announce = DyldSymbol(dyld, "__ZN5dyld423ExternallyViewableState14addDyldSimInfoEPKcy");
    distance = start && announce ? (uint64_t)(announce - start) : 0;
  });
  return distance;
}

static void SpeedUp(const sr_exception_msg_t *m) {
  mach_port_t thread = m->thread.name, task = m->task.name;
  int pid = 0;
  arm_thread_state64_t state;
  arm_debug_state64_t debug = { 0 };
  mach_msg_type_number_t n = ARM_THREAD_STATE64_COUNT;
  pid_for_task(task, &pid);
  thread_get_state(thread, ARM_THREAD_STATE64, (thread_state_t)&state, &n);
  if (m->exception == EXC_BREAKPOINT) {
    SpeedUpPathSearch(task, state.__x[2]);
    thread_set_state(thread, ARM_DEBUG_STATE64, (thread_state_t)&debug, ARM_DEBUG_STATE64_COUNT);
    kill(pid, SIGWINCH);
  } else if (m->code[1] == SIGTRAP) {
    if (ToAnnouncement()) {
      debug.__bvr[0] = arm_thread_state64_get_pc(state) + ToAnnouncement();
      debug.__bcr[0] = kEnabled;
      thread_set_state(thread, ARM_DEBUG_STATE64, (thread_state_t)&debug, ARM_DEBUG_STATE64_COUNT);
    } else {
      kill(pid, SIGWINCH);
    }
    ptrace(PT_THUPDATE, pid, (caddr_t)(uintptr_t)thread, 0);
  } else {
    task_set_exception_ports(task, EXC_MASK_SOFTWARE | EXC_MASK_BREAKPOINT, MACH_PORT_NULL, EXCEPTION_DEFAULT, THREAD_STATE_NONE);
    ptrace(PT_DETACH, pid, (caddr_t)1, 0);
  }
}

static mach_port_t DebuggerPort(void) {
  static mach_port_t port;
  static dispatch_source_t source;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
    mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND);
    dispatch_queue_t queue = dispatch_queue_create("dev.simrun.loading", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INITIATED, 0));
    source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, port, 0, queue);
    dispatch_source_set_event_handler(source, ^{
      sr_exception_msg_t m;
      while (!mach_msg(&m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof m, port, 0, 0)) {
        SpeedUp(&m);
        sr_exception_reply_t reply = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSGH_BITS_REMOTE(m.h.msgh_bits), 0), .msgh_size = sizeof reply,
                                              .msgh_remote_port = m.h.msgh_remote_port, .msgh_id = m.h.msgh_id + 100 },
                                       .ndr = NDR_record, .result = KERN_SUCCESS };
        mach_msg(&reply.h, MACH_SEND_MSG, sizeof reply, 0, 0, 0, 0);
        mach_port_deallocate(mach_task_self(), m.thread.name);
        mach_port_deallocate(mach_task_self(), m.task.name);
      }
    });
    dispatch_resume(source);
  });
  return port;
}

int SRSpawnLoadingFast(NSArray<NSString *> *argv, NSArray<NSString *> *env, mach_port_t port, mach_port_t bootstrap, const int fds[3], pid_t *pid) {
  NSMutableArray *kept = [NSMutableArray array];   // the app's DYLD_ variables aren't for simbox
  for (NSString *kv in env) {
    [kept addObject:[kv hasPrefix:@"DYLD_"] ? [@"SIMBOX_" stringByAppendingString:kv] : kv];
  }
  NSArray *box = [@[ SREnvironment.simboxPath, @"--debugged" ] arrayByAddingObjectsFromArray:argv];
  return SRSpawn(box, kept, @"/", port, bootstrap, DebuggerPort(), fds, pid);
}
