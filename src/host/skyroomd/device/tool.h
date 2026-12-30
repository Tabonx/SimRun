// tool.h — SkyRoom's own programs for the Simulator side (src/sim/simstore), run in a runtime's simns.
#pragma once
#import <Foundation/Foundation.h>
#include <mach/mach.h>

// Runs the program at `exe` on the runtime at `root` in the namespace `port` (send right; consumed), its simulator environment with
// `variables` in it, and waits for it. Its exit status, or -1. `output` gets what it prints; without, that goes to
// SkyRoom's log.
int SRRunTool(NSString *exe, NSArray<NSString *> *args, NSString *root, NSDictionary<NSString *, NSString *> *variables,
              mach_port_t port, NSData **output);
