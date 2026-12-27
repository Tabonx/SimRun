// loading.h: loading an app's libraries in a fraction of the time, by changing its dyld_sim before that runs (docs/launch.md).
#pragma once
#import <Foundation/Foundation.h>
#include <mach/mach.h>

// SRSpawn (spawn.h) in "/" of a process whose dyld_sim finds loaded libraries fast. With an unknown dyld it only loads slowly.
int SRSpawnLoadingFast(NSArray<NSString *> *argv, NSArray<NSString *> *env, mach_port_t port, mach_port_t bootstrap, const int fds[3], pid_t *pid);
