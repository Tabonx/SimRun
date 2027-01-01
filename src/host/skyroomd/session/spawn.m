// spawn.m: see spawn.h.
#import "spawn.h"
#import "device/environment.h"
#include "approle.h"
#include "loading.h"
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
            const int fds[3], int keptOpen, BOOL loadingFast, pid_t *pid) {
  posix_spawnattr_t attr;
  posix_spawnattr_init(&attr);
  posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF);
  sigset_t signals;   // not the ones we ignore: SIGTERM ends it
  sigfillset(&signals);
  posix_spawnattr_setsigdefault(&attr, &signals);
  SRSpawnAsApp(&attr);
  if (bootstrap) {
    posix_spawnattr_setspecialport_np(&attr, bootstrap, TASK_BOOTSTRAP_PORT);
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
  if (keptOpen >= 0) {
    posix_spawn_file_actions_addinherit_np(&fa, keptOpen);
  }
  if (cwd.length) {
    posix_spawn_file_actions_addchdir_np(&fa, cwd.UTF8String);
  }
  // registered ports are inherited by posix_spawn's children; the register is the process's, so only the main thread spawns
  mach_ports_register(mach_task_self(), &port, 1);
  char **cargv = CStrings(argv), **cenv = CStrings(env);
  int error = loadingFast ? SpawnLoadingFast(pid, SREnvironment.simboxPath.fileSystemRepresentation, &fa, &attr, cargv, cenv)
                          : posix_spawn(pid, cargv[0], &fa, &attr, cargv, cenv);
  free(cargv);
  free(cenv);
  mach_ports_register(mach_task_self(), NULL, 0);
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&attr);
  return error;
}
