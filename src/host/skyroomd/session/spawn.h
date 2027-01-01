// spawn.h: starting a Simulator process.
#pragma once
#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include <spawn.h>

// posix_spawn of argv[0], or SpawnLoadingFast (loading.h): `port` is what it finds in mach_ports_lookup()[0], `bootstrap` its launchd (a simns namespace),
// fds its stdio (-1: ours), `keptOpen` a file of ours it has open too (-1: none). It gets nothing else of ours. Main thread. Returns 0 or an errno.
int SRSpawn(NSArray<NSString *> *argv, NSArray<NSString *> *env, NSString *cwd, mach_port_t port, mach_port_t bootstrap,
            const int fds[3], int keptOpen, BOOL loadingFast, pid_t *pid);
