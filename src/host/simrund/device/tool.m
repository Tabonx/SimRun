// tool.m — see tool.h.
#import "tool.h"
#import "environment.h"
#include <spawn.h>
#include <sys/wait.h>

extern int posix_spawnattr_setspecialport_np(posix_spawnattr_t *, mach_port_t, int);

NSString *SRToolPath(NSString *name, NSString *root) {
  return [[SREnvironment libraryDirectoryForPlatform:[SRRuntime runtimeAtRoot:root].platform] stringByAppendingPathComponent:name];
}

int SRRunTool(NSString *exe, NSArray<NSString *> *args, NSString *root, NSDictionary<NSString *, NSString *> *variables,
              mach_port_t port, NSData **output) {
  NSMutableDictionary *vars = [[SREnvironment simulatorVariablesForRoot:root] mutableCopy];
  vars[@"XPC_SIMULATOR_LAUNCHD_NAME"] = @"dev.simrun.simns";
  vars[@"XPC_FLAGS"] = @"0x0";
  [vars addEntriesFromDictionary:variables ?: @{}];
  NSMutableArray<NSString *> *env = [NSMutableArray array];
  for (NSString *kv in [SREnvironment environment:[SREnvironment processEnvironment] withOverrides:vars]) {
    if (![kv hasPrefix:@"DYLD_INSERT_LIBRARIES="]) {
      [env addObject:kv];
    }
  }
  char **cenv = calloc(env.count + 1, sizeof(char *)), **argv = calloc(args.count + 2, sizeof(char *));
  for (NSUInteger i = 0; i < env.count; i++) {
    cenv[i] = (char *)env[i].UTF8String;
  }
  argv[0] = (char *)exe.UTF8String;
  for (NSUInteger i = 0; i < args.count; i++) {
    argv[i + 1] = (char *)args[i].UTF8String;
  }
  NSPipe *pipe = output ? [NSPipe pipe] : nil;
  posix_spawnattr_t at;
  posix_spawnattr_init(&at);
  posix_spawnattr_setspecialport_np(&at, port, TASK_BOOTSTRAP_PORT);
  posix_spawnattr_setflags(&at, POSIX_SPAWN_CLOEXEC_DEFAULT);
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  for (int i = 0; i < 3; i++) {
    if (i == 1 && pipe) {
      posix_spawn_file_actions_adddup2(&fa, pipe.fileHandleForWriting.fileDescriptor, i);
    } else {
      posix_spawn_file_actions_addinherit_np(&fa, i);
    }
  }
  pid_t pid = 0;
  int r = port ? posix_spawn(&pid, argv[0], &fa, &at, argv, cenv) : EINVAL;
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&at);
  free(cenv);
  free(argv);
  if (port) {
    mach_port_deallocate(mach_task_self(), port);
  }
  [pipe.fileHandleForWriting closeFile];
  if (r) {
    fprintf(stderr, "[tool] spawn %s: %s\n", exe.UTF8String, strerror(r));
    return -1;
  }
  if (output) {
    *output = [pipe.fileHandleForReading readDataToEndOfFile];
  }
  int st = 0;
  while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
  return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}
