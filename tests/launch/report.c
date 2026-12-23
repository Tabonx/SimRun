// Inserted into an app (simrun run --insert) by tests/launch/test_launch.py: says what the process it runs in was given.
#include <mach/mach.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef BUILD
#define BUILD 1
#endif

__attribute__((constructor)) static void Report(int argc, char **argv, char **envp) {
  char cwd[1024] = "";
  getcwd(cwd, sizeof cwd);
  int files = 0, variables = 0;
  struct stat s;
  for (int i = 0; i < 256; i++) {
    files += fstat(i, &s) == 0;
  }
  while (envp[variables]) {
    variables++;
  }
  mach_port_t bootstrap = MACH_PORT_NULL;
  task_get_bootstrap_port(mach_task_self(), &bootstrap);
  dprintf(2, "REPORT {\"build\": %d, \"pid\": %d, \"argc\": %d, \"last\": \"%s\", \"home\": \"%s\", \"cwd\": \"%s\", \"word\": \"%s\", "
             "\"files\": %d, \"variables\": %d, \"spare\": %s, \"bootstrap\": %s}\n",
          BUILD, getpid(), argc, argv[argc - 1], getenv("HOME"), cwd, getenv("LAUNCH_WORD") ?: "", files, variables,
          getenv("SIMRUN_SPARE_0") || getenv("SIMRUN_TEMPLATE") ? "true" : "false", bootstrap ? "true" : "false");
}
