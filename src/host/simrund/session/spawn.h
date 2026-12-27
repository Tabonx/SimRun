// spawn.h: starting a Simulator process.
#pragma once
#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include <spawn.h>

// posix_spawn of argv[0]: `port` is what it finds in mach_ports_lookup()[0], `bootstrap` its launchd (a simns namespace),
// `debugger` (or null) gets its breakpoints and signals as exceptions, fds are its stdio (-1: ours). It gets nothing else of ours. Main thread. Returns 0 or an errno.
int SRSpawn(NSArray<NSString *> *argv, NSArray<NSString *> *env, NSString *cwd, mach_port_t port, mach_port_t bootstrap,
            mach_port_t debugger, const int fds[3], pid_t *pid);
