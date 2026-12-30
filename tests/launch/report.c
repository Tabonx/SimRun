// Inserted into an app (skyroom run --insert) by tests/launch/test_launch.py: says what the process it runs in was given.
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach.h>
#include <pthread.h>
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
  char temporary[1024] = "";
  confstr(_CS_DARWIN_USER_TEMP_DIR, temporary, sizeof temporary);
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
  thread_extended_info_data_t thread;
  mach_msg_type_number_t n = THREAD_EXTENDED_INFO_COUNT;
  thread_info(pthread_mach_thread_np(pthread_self()), THREAD_EXTENDED_INFO, (thread_info_t)&thread, &n);
  Boolean accessibility = CFPreferencesGetAppBooleanValue(CFSTR("ApplicationAccessibilityEnabled"), CFSTR("com.apple.Accessibility"), NULL);
  dprintf(2, "REPORT {\"build\": %d, \"pid\": %d, \"argc\": %d, \"last\": \"%s\", \"home\": \"%s\", \"temporary\": \"%s\", \"cwd\": \"%s\", \"word\": \"%s\", "
             "\"files\": %d, \"variables\": %d, \"spare\": %s, \"bootstrap\": %s, \"priority\": %d, "
             "\"qos\": %d, \"accessibility\": %s}\n",
          BUILD, getpid(), argc, argv[argc - 1], getenv("HOME"), temporary, cwd, getenv("LAUNCH_WORD") ?: "", files, variables,
          getenv("SKYROOM_SPARE_0") || getenv("SKYROOM_TEMPLATE") ? "true" : "false", bootstrap ? "true" : "false", thread.pth_priority, qos_class_self(),
          accessibility ? "true" : "false");
}
