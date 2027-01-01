// template.h: launch templates (docs/launch.md): for each app that has run, a process of it that stopped right after dyld
// had loaded it. A launch is a fork of that. Main thread only.
#pragma once
#import <Foundation/Foundation.h>
#include <mach/mach.h>

@interface SRTemplate : NSObject
// Forks the app: its pid, or 0 if that didn't work (then spawn it). onExit gets its raw wait(2) status, or 0 if the
// template died first.
- (pid_t)launchArgv:(NSArray<NSString *> *)argv env:(NSArray<NSString *> *)env cwd:(NSString *)cwd session:(mach_port_t)session
          bootstrap:(mach_port_t)bootstrap fds:(const int[3])fds onExit:(void (^)(int status))onExit;
- (void)forget:(pid_t)app;   // one that may never end
@end

@interface SRTemplates : NSObject
- (instancetype)initWithMost:(NSUInteger)most;   // the ones used last are kept
// Calls `then` with a template for launching argv with env, now or once it has loaded, or with nil if there can't be one:
// spawn the app. `bootstrap` makes a namespace for a new template.
- (void)templateForArgv:(NSArray<NSString *> *)argv env:(NSArray<NSString *> *)env bootstrap:(mach_port_t (^)(void))bootstrap
                   then:(void (^)(SRTemplate *t))then;
- (void)renewIn:(NSString *)folder;   // what was built there: loads its templates anew
- (void)removeAll;   // SkyRoom quits
@end
