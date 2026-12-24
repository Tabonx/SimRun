// approle.h: the scheduling role of an app and its web views' processes. A process nobody gives a role runs its main
// thread at priority 31, like any background tool, and on a busy Mac waits behind everything with a user interface. An
// app in the Simulator gets 47 as the focal one; this is the role for one that is on screen without being it: 46, so the
// app the user is in stays ahead. The role counts only for threads with a QoS class of a user interface, which the main
// thread of a process spawned as an app gets. A fork has no role until it takes one.
#pragma once
#include <spawn.h>
#include <sys/resource.h>
#define SR_PRIO_DARWIN_ROLE 6           // sys/resource_private.h: for setpriority()
#define SR_ROLE_UI_NON_FOCAL 4
#define SR_PROCESS_TYPE_APP 0x100       // spawn_private.h: POSIX_SPAWN_PROC_TYPE_APP_DEFAULT
extern int posix_spawnattr_set_darwin_role_np(posix_spawnattr_t *, uint64_t);
extern int posix_spawnattr_setprocesstype_np(posix_spawnattr_t *, int);

static inline void SRSpawnAsApp(posix_spawnattr_t *attr) {
  posix_spawnattr_setprocesstype_np(attr, SR_PROCESS_TYPE_APP);
  posix_spawnattr_set_darwin_role_np(attr, SR_ROLE_UI_NON_FOCAL);
}
