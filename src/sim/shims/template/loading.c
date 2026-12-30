// loading.c: see loading.h.
//
// macOS gives nobody the task port of an app, but a process may ask its parent to debug it. simbox does and becomes the app:
//   1. The kernel stops it at the first instruction of the Mac's dyld. We set a hardware breakpoint where that dyld
//      announces the dyld_sim it has mapped.
//   2. There we change dyld_sim, and send the process a signal that means nothing.
//   3. A debugger can only leave a process that is stopped by a signal, so we leave at that one.
#include "loading.h"
#include "dyld.h"
#include <dispatch/dispatch.h>
#include <errno.h>
#include <mach-o/dyld_images.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>

enum { kLetGo = 11, kUpdate = 13 };   // PT_DETACH, PT_THUPDATE: the Simulator's SDK has no <sys/ptrace.h>
extern int ptrace(int request, pid_t pid, char *address, int data);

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

static dispatch_semaphore_t gStarted;   // a process is done with exec: gStartedPid, not always the one that is waited for
static _Atomic pid_t gStartedPid;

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
  if (pid_for_task(task, &pid) || pid <= 0) {   // it has ended meanwhile
    return;
  }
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
    ptrace(kUpdate, pid, (char *)(uintptr_t)thread, 0);
    gStartedPid = pid;
    dispatch_semaphore_signal(gStarted);
  } else {
    thread_set_state(thread, ARM_DEBUG_STATE64, (thread_state_t)&debug, ARM_DEBUG_STATE64_COUNT);
    task_set_exception_ports(task, EXC_MASK_SOFTWARE | EXC_MASK_BREAKPOINT, MACH_PORT_NULL, EXCEPTION_DEFAULT, THREAD_STATE_NONE);
    ptrace(kLetGo, pid, (char *)1, 0);
    if (m->code[1] != SIGWINCH) {
      kill(pid, (int)m->code[1]);
    }
  }
}

static mach_port_t DebuggerPort(void) {
  static mach_port_t port;
  static dispatch_source_t source;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    gStarted = dispatch_semaphore_create(0);
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
    mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND);
    dispatch_queue_t queue = dispatch_queue_create("com.tabonx.skyroom.loading", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INITIATED, 0));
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

static void SetExceptionPort(posix_spawnattr_t *attributes, mach_port_t port) {
  posix_spawnattr_setexceptionports_np(attributes, EXC_MASK_SOFTWARE | EXC_MASK_BREAKPOINT, port,
                                       (exception_behavior_t)(EXCEPTION_DEFAULT | MACH_EXCEPTION_CODES), ARM_THREAD_STATE64);
}

static void End(pid_t pid) {
  int status = 0;
  kill(pid, SIGKILL);
  while (waitpid(pid, &status, 0) == pid ? WIFSTOPPED(status) : errno == EINTR) {   // it also tells of one that is debugged and stops
  }
}

int SpawnLoadingFast(pid_t *pid, const char *simbox, const posix_spawn_file_actions_t *actions, posix_spawnattr_t *attributes,
                     char *const argv[], char *const env[]) {
  short flags = 0;
  sigset_t none;   // SIGWINCH must arrive, and a server started from a thread of a dispatch queue has every signal blocked
  sigemptyset(&none);
  posix_spawnattr_getflags(attributes, &flags);
  posix_spawnattr_setflags(attributes, (short)(flags | POSIX_SPAWN_SETSIGMASK));
  posix_spawnattr_setsigmask(attributes, &none);
  SetExceptionPort(attributes, DebuggerPort());
  int argc = 0, envc = 0;
  while (argv[argc]) {
    argc++;
  }
  while (env[envc]) {
    envc++;
  }
  char **boxed = calloc((size_t)argc + 3, sizeof *boxed), **kept = calloc((size_t)envc + 1, sizeof *kept);
  boxed[0] = (char *)simbox;
  boxed[1] = "--debugged";
  memcpy(boxed + 2, argv, (size_t)argc * sizeof *argv);
  for (int i = 0; i < envc; i++) {   // the DYLD_ variables aren't for simbox
    asprintf(&kept[i], "%s%s", strncmp(env[i], "DYLD_", 5) ? "" : "SIMBOX_", env[i]);
  }
  // Nobody may learn the pid before it is the app's: the kernel stops for good what is suspended in the middle of exec, as
  // runningboardd does, and then everyone who asks for that process, such as ps.
  static pthread_mutex_t one = PTHREAD_MUTEX_INITIALIZER;
  pid_t started = 0;
  pthread_mutex_lock(&one);
  gStartedPid = 0;
  int error = posix_spawn(&started, simbox, actions, attributes, boxed, kept);
  bool failed = false;   // it takes too long, or simbox has ended because it couldn't become the program
  uint64_t due = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 5 * NSEC_PER_SEC;
  while (!error && !failed && gStartedPid != started) {
    if (dispatch_semaphore_wait(gStarted, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC))) {
      siginfo_t ended = { 0 };
      waitid(P_PID, (id_t)started, &ended, WEXITED | WNOHANG | WNOWAIT);
      bool over = ended.si_pid == started || clock_gettime_nsec_np(CLOCK_UPTIME_RAW) > due;
      failed = over && gStartedPid != started;   // else it was told of meanwhile, and a second start would run it twice
    }
  }
  pthread_mutex_unlock(&one);
  if (failed) {
    End(started);
    SetExceptionPort(attributes, MACH_PORT_NULL);
    error = posix_spawn(&started, argv[0], actions, attributes, argv, env);
  }
  *pid = error ? 0 : started;
  for (int i = 0; i < envc; i++) {
    free(kept[i]);
  }
  free(kept);
  free(boxed);
  return error;
}
