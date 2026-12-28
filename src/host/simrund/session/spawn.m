// spawn.m: see spawn.h.
#import "spawn.h"
#include "approle.h"
#include <signal.h>

extern int posix_spawnattr_setspecialport_np(posix_spawnattr_t *, mach_port_t, int);
extern int posix_spawn_file_actions_addchdir_np(posix_spawn_file_actions_t *, const char *);

static char **CStrings(NSArray<NSString *> *strings) {
  char **c = calloc(strings.count + 1, sizeof(char *));
  for (NSUInteger i = 0; i < strings.count; i++) {
    c[i] = (char *)strings[i].UTF8String;
  }
  return c;
}

int SRSpawn(NSArray<NSString *> *argv, NSArray<NSString *> *env, NSString *cwd, mach_port_t port, mach_port_t bootstrap,
            mach_port_t debugger, const int fds[3], pid_t *pid) {
  posix_spawnattr_t attr;
  posix_spawnattr_init(&attr);
  posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK);
  sigset_t signals;   // not the ones we ignore: SIGTERM ends it
  sigfillset(&signals);
  posix_spawnattr_setsigdefault(&attr, &signals);
  sigset_t none;   // a server started from a thread of a dispatch queue has every signal blocked
  sigemptyset(&none);
  posix_spawnattr_setsigmask(&attr, &none);
  SRSpawnAsApp(&attr);
  if (bootstrap) {
    posix_spawnattr_setspecialport_np(&attr, bootstrap, TASK_BOOTSTRAP_PORT);
  }
  if (debugger) {
    posix_spawnattr_setexceptionports_np(&attr, EXC_MASK_SOFTWARE | EXC_MASK_BREAKPOINT, debugger, (exception_behavior_t)(EXCEPTION_DEFAULT | MACH_EXCEPTION_CODES), ARM_THREAD_STATE64);
  }
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  for (int i = 0; i < 3; i++) {
    if (fds[i] >= 0) {
      posix_spawn_file_actions_adddup2(&fa, fds[i], i);
    } else {
      posix_spawn_file_actions_addinherit_np(&fa, i);
    }
  }
  if (cwd.length) {
    posix_spawn_file_actions_addchdir_np(&fa, cwd.UTF8String);
  }
  // registered ports are inherited by posix_spawn's children; the register is the process's, so only the main thread spawns
  mach_ports_register(mach_task_self(), &port, 1);
  char **cargv = CStrings(argv), **cenv = CStrings(env);
  int error = posix_spawn(pid, cargv[0], &fa, &attr, cargv, cenv);
  free(cargv);
  free(cenv);
  mach_ports_register(mach_task_self(), NULL, 0);
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&attr);
  return error;
}
