// loading.h: starting a Simulator process that loads its libraries in a fraction of the time, for its dyld_sim is changed before
// that runs (docs/launch.md).
#pragma once
#include <spawn.h>

// posix_spawn of argv[0] by way of `simbox`, its path. With an unknown dyld, or when simbox takes too long, the process only loads slowly.
int SpawnLoadingFast(pid_t *pid, const char *simbox, const posix_spawn_file_actions_t *actions, posix_spawnattr_t *attributes,
                     char *const argv[], char *const env[]);
