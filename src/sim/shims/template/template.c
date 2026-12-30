// template.dylib: makes the process it is inserted into a template that SkyRoom forks the app from (include/template_proto.h).
//
// It links only libSystem and is inserted first, so its constructor runs before every initializer but libSystem's: dyld
// has loaded and bound everything (over a second for a big app on a Simulator runtime, which has no prebuilt loaders),
// and the process still has one thread. A fork of it goes on from here as if it had just been started, once it has the
// ports, descriptors, arguments and environment of its own.
#include "approle.h"
#include "dyld.h"
#include "template_proto.h"
#include <crt_externs.h>
#include <errno.h>
#include <mach-o/dyld.h>
#include <mach-o/dyld_images.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/wait.h>
#include <unistd.h>

extern mach_port_name_t mach_reply_port(void);
extern int fileport_makefd(mach_port_t);
extern void xpc_atfork_child(void);
extern mach_port_t bootstrap_port;

typedef struct {
  mach_msg_header_t h;
  mach_msg_body_t b;
  mach_msg_port_descriptor_t session, bootstrap;
} ports_msg_t;

static mach_port_t gSkyRoom, gCommands;
static int gEvents;
static int gArgc, gEnvironmentSize;
static char **gArgv, **gEnvironment;
static char *gArguments;             // the text of the arguments
static size_t gArgumentsSize;
static mach_port_t *gDyldPorts[3];   // what the two dylds (the Mac's and dyld_sim) keep of the port space

// ---------------------------------------------------------------- dyld's own idea of the task
// Each dyld has a private copy of mach_task_self(), and the Mac's one of the reply port. A fork gets a new port space, in
// which those names are something else; libSystem's fork handlers fix only its own.
static int FindDyldPorts(const struct mach_header_64 *sim) {
  struct task_dyld_info info;
  mach_msg_type_number_t n = TASK_DYLD_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_DYLD_INFO, (task_info_t)&info, &n)) {
    return 0;
  }
  const struct mach_header_64 *mac = (const void *)((const struct dyld_all_image_infos *)info.all_image_info_addr)->dyldImageLoadAddress;
  gDyldPorts[0] = DyldSymbol(sim, "_mach_task_self_");
  gDyldPorts[1] = DyldSymbol(mac, "_mach_task_self_");
  gDyldPorts[2] = DyldSymbol(mac, "__task_reply_port");
  return sim != mac && gDyldPorts[0] && gDyldPorts[1] && gDyldPorts[2] && *gDyldPorts[0] == mach_task_self() &&
         *gDyldPorts[1] == mach_task_self();
}

// ---------------------------------------------------------------- a launch
// The QoS class libpthread keeps for this thread, in its reserved slot 4: what libdispatch gives the work the thread hands
// to others. Setting a policy clears it.
static uintptr_t *QoSClass(void) {
  uintptr_t slots;
  __asm__("mrs %0, TPIDRRO_EL0" : "=r"(slots));
  return (uintptr_t *)(slots & ~(uintptr_t)7) + 4;
}

// What ps shows: the text of the first arguments, which stays where the kernel put it. `strings` follow each other.
static void ShowArguments(const char *strings, size_t size) {
  char *text = gArguments;
  size = size < gArgumentsSize ? size : gArgumentsSize - 1;
  memcpy(text, strings, size);
  memset(text + size, 0, gArgumentsSize - size);
}

static void Die(void) {
  kill(getpid(), SIGKILL);
}

// dyld goes on to pass main() and the initializers the vectors on the stack, so arguments and environment are replaced in
// place. Before the fork, in which libSystem reads TMPDIR and keeps it. Returns the folder to start in.
static const char *ReplaceArguments(const sr_template_launch_msg_t *m) {
  char *s = m->strings.address;
  for (int i = 0; i < gArgc; i++, s += strlen(s) + 1) {
    gArgv[i] = s;
  }
  for (uint32_t i = 0; i < m->envc; i++, s += strlen(s) + 1) {
    gEnvironment[i] = s;
  }
  gEnvironment[m->envc] = NULL;
  *_NSGetEnviron() = gEnvironment;
  return s;
}

// In the fork: becomes the app.
static void BecomeApp(const char *folder, const int fds[3], mach_port_t handover) {
  *gDyldPorts[0] = *gDyldPorts[1] = mach_task_self();
  *gDyldPorts[2] = mach_reply_port();
  setpriority(SR_PRIO_DARWIN_ROLE, 0, SR_ROLE_UI_NON_FOCAL);
  // The role raises only threads with a QoS class, which the kernel gives the main thread in exec and nobody can in a
  // fork (EPERM): from the 31 of a thread without one to the 46 it would have. A nice value, which a server that a build
  // started has for good, lowers only the former.
  thread_precedence_policy_data_t above = { 46 - 31 + getpriority(PRIO_PROCESS, 0) };
  uintptr_t qos = *QoSClass();
  thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_PRECEDENCE_POLICY, (thread_policy_t)&above, THREAD_PRECEDENCE_POLICY_COUNT);
  *QoSClass() = qos;
  mach_port_t reply = mach_reply_port();
  struct {
    ports_msg_t m;
    mach_msg_trailer_t t;
  } p = { .m.h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE), .msgh_size = sizeof p.m.h,
                   .msgh_remote_port = handover, .msgh_local_port = reply, .msgh_id = SR_MSG_TEMPLATE_PORTS } };
  if (mach_msg(&p.m.h, MACH_SEND_MSG | MACH_RCV_MSG | MACH_RCV_TIMEOUT, sizeof p.m.h, sizeof p, reply, 10000, 0) ||
      p.m.h.msgh_id != SR_MSG_TEMPLATE_PORTS) {
    Die();
  }
  mach_port_mod_refs(mach_task_self(), reply, MACH_PORT_RIGHT_RECEIVE, -1);
  mach_port_deallocate(mach_task_self(), handover);
  // libxpc makes its connection to launchd again from the first registered port, which is where it left the parent's
  mach_port_t bootstrap = p.m.bootstrap.name, session = p.m.session.name;
  if (task_set_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, bootstrap) || mach_ports_register(mach_task_self(), &bootstrap, 1)) {
    Die();
  }
  xpc_atfork_child();
  bootstrap_port = bootstrap;
  mach_ports_register(mach_task_self(), &session, 1);
  mach_port_deallocate(mach_task_self(), session);

  for (int i = 0; i < 3; i++) {
    dup2(fds[i], i);
  }
  for (int i = 0; i < 3; i++) {
    close(fds[i]);
  }
  const char *last = gArgv[gArgc - 1];
  ShowArguments(gArgv[0], (size_t)(last + strlen(last) + 1 - gArgv[0]));
  if (*folder && chdir(folder)) {
    // as for a spawn into a directory that is gone; the app finds out by itself
  }
}

static void Tell(mach_port_t to, mach_msg_type_name_t disposition, int id, pid_t pid, int status) {
  sr_template_app_msg_t m = { .h = { .msgh_bits = MACH_MSGH_BITS(disposition, 0), .msgh_size = sizeof m, .msgh_remote_port = to, .msgh_id = id },
                              .pid = pid, .status = status };
  mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, 0, 5000, 0);
}

// The fork's own ports, once it asks for them: no right but the bootstrap port and, for libxpc, the registered ports
// is there in a fork.
static void HandOver(mach_port_t handover, const sr_template_launch_msg_t *launch) {
  struct {
    mach_msg_header_t h;
    mach_msg_max_trailer_t t;
  } asked = { 0 };
  if (mach_msg(&asked.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof asked, handover, 10000, 0)) {
    return;   // it died; its exit is noticed as any other
  }
  ports_msg_t p = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0) | MACH_MSGH_BITS_COMPLEX, .msgh_size = sizeof p,
                           .msgh_remote_port = asked.h.msgh_remote_port, .msgh_id = SR_MSG_TEMPLATE_PORTS },
                    .b = { 2 }, .session = launch->session, .bootstrap = launch->bootstrap };
  p.session.disposition = p.bootstrap.disposition = MACH_MSG_TYPE_COPY_SEND;
  mach_msg(&p.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof p, 0, 0, 5000, 0);
}

// Tells how an app ended. The kernel says that it has (NOTE_EXIT) a moment before waitpid() knows, so this waits.
static void Reap(pid_t pid) {
  int status;
  if (waitpid(pid, &status, 0) == pid) {
    Tell(gSkyRoom, MACH_MSG_TYPE_COPY_SEND, SR_MSG_TEMPLATE_EXIT, pid, status);
  }
}

// Returns 1 in the fork.
static int Launch(sr_template_launch_msg_t *m) {
  int fds[3], error = 0;
  for (int i = 0; i < 3; i++) {
    fds[i] = fileport_makefd(m->fds[i].name);
    error = fds[i] < 0 ? errno : error;
  }
  if ((int)m->argc != gArgc || (int)m->envc > gEnvironmentSize) {
    error = EINVAL;
  }
  mach_port_t handover = MACH_PORT_NULL, launchd = MACH_PORT_NULL, me = mach_task_self();
  pid_t pid = 0;
  if (!error) {
    task_get_special_port(me, TASK_BOOTSTRAP_PORT, &launchd);
    mach_port_allocate(me, MACH_PORT_RIGHT_RECEIVE, &handover);
    mach_port_insert_right(me, handover, handover, MACH_MSG_TYPE_MAKE_SEND);
    task_set_special_port(me, TASK_BOOTSTRAP_PORT, handover);
    const char *folder = ReplaceArguments(m);
    pid = fork();
    if (pid == 0) {
      mach_port_t mine = MACH_PORT_NULL;
      task_get_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, &mine);
      BecomeApp(folder, fds, mine);
      return 1;
    }
    error = pid < 0 ? errno : 0;
    task_set_special_port(me, TASK_BOOTSTRAP_PORT, launchd);
    mach_port_deallocate(me, launchd);
  }
  Tell(m->h.msgh_remote_port, MACH_MSG_TYPE_MOVE_SEND_ONCE, SR_MSG_TEMPLATE_LAUNCHED, pid > 0 ? pid : 0, error);
  m->h.msgh_remote_port = MACH_PORT_NULL;
  if (pid > 0) {
    struct kevent e;
    EV_SET(&e, pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
    if (kevent(gEvents, &e, 1, NULL, 0, NULL)) {   // it has exited already
      Reap(pid);
    } else {
      HandOver(handover, m);
    }
  }
  if (handover) {
    mach_port_destruct(me, handover, -1, 0);
  }
  for (int i = 0; i < 3; i++) {
    if (fds[i] >= 0) {
      close(fds[i]);
    }
  }
  mach_msg_destroy(&m->h);
  return 0;
}


// ---------------------------------------------------------------- the template
static int SayReady(void) {
  size_t size = 0, used = 0;
  uint32_t n = _dyld_image_count();
  for (int pass = 0; pass < 2; pass++) {
    static char *paths;
    if (pass && !(paths = malloc(size + 1))) {
      return 0;
    }
    for (uint32_t i = 0; i < n; i++) {
      const char *path = _dyld_get_image_name(i);
      if (_dyld_get_image_header(i)->flags & MH_DYLIB_IN_CACHE) {
        continue;
      }
      if (pass) {
        memcpy(paths + used, path, strlen(path) + 1);
        used += strlen(path) + 1;
      } else {
        size += strlen(path) + 1;
      }
    }
    if (pass) {
      sr_template_ready_msg_t m = {
        .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0) | MACH_MSGH_BITS_COMPLEX, .msgh_size = sizeof m,
               .msgh_remote_port = gSkyRoom, .msgh_id = SR_MSG_TEMPLATE_READY },
        .b = { 2 },
        .commands = { .name = gCommands, .disposition = MACH_MSG_TYPE_MAKE_SEND, .type = MACH_MSG_PORT_DESCRIPTOR },
        .files = { .address = paths, .size = (mach_msg_size_t)used, .copy = MACH_MSG_VIRTUAL_COPY, .type = MACH_MSG_OOL_DESCRIPTOR },
      };
      kern_return_t kr = mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, 0, 5000, 0);
      free(paths);
      return kr == KERN_SUCCESS;
    }
  }
  return 0;
}

__attribute__((constructor)) static void TemplateStart(int argc, char **argv, char **envp) {
  if (!getenv(SR_TEMPLATE_VARIABLE)) {
    return;
  }
  gArgc = argc;
  gArgv = argv;
  gEnvironment = envp;
  while (envp[gEnvironmentSize]) {
    gEnvironmentSize++;
  }
  thread_act_array_t threads = NULL;
  mach_msg_type_number_t threadCount = 0, portCount = 0;
  mach_port_array_t ports = NULL;
  task_threads(mach_task_self(), &threads, &threadCount);
  mach_ports_lookup(mach_task_self(), &ports, &portCount);
  const struct mach_header_64 *dyld = SimDyld(__builtin_return_address(0));
  if (threadCount != 1 || !portCount || !ports[0] || !FindDyldPorts(dyld)) {
    _exit(1);   // a fork would have only this thread, or a dyld that can't go on: SkyRoom spawns the app instead
  }
  SpeedUpPathSearch(mach_task_self(), (vm_address_t)dyld);   // if SkyRoom could not (loading.c)
  gSkyRoom = ports[0];
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &gCommands);
  struct kevent changes[2];
  EV_SET(&changes[0], gCommands, EVFILT_MACHPORT, EV_ADD, 0, 0, NULL);
  EV_SET(&changes[1], getppid(), EVFILT_PROC, EV_ADD, NOTE_EXIT, 0, NULL);
  gEvents = kqueue();
  if (gEvents < 0 || kevent(gEvents, changes, 2, NULL, 0, NULL) || !SayReady()) {
    _exit(1);
  }
  const char *name = strrchr(argv[0], '/');
  char title[256];
  int length = snprintf(title, sizeof title, "skyroom: ready to launch %.200s", name ? name + 1 : argv[0]);
  gArguments = argv[0];
  gArgumentsSize = (size_t)(argv[argc - 1] + strlen(argv[argc - 1]) + 1 - argv[0]);
  ShowArguments(title, (size_t)length + 1);
  pid_t skyroom = getppid();
  for (;;) {
    struct kevent e;
    if (kevent(gEvents, NULL, 0, &e, 1, NULL) != 1) {
      continue;
    }
    if (e.filter == EVFILT_PROC && e.ident == (uintptr_t)skyroom) {
      _exit(0);
    }
    if (e.filter == EVFILT_PROC) {
      Reap((pid_t)e.ident);
    } else if (e.filter == EVFILT_MACHPORT) {
      struct {
        sr_template_launch_msg_t m;
        mach_msg_max_trailer_t t;
      } r;
      while (!mach_msg(&r.m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof r, gCommands, 0, 0)) {
        if (r.m.h.msgh_id != SR_MSG_TEMPLATE_LAUNCH) {
          mach_msg_destroy(&r.m.h);
        } else if (Launch(&r.m)) {
          return;
        }
      }
    }
  }
}
