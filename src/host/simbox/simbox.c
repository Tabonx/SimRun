// simbox <sandbox profile> <executable> [args...]: becomes the executable, confined by the profile (docs/isolation.md).
// A process can only sandbox itself, and dyld in the app has loaded SimRun's libraries before any of our code runs there.
// simbox --debugged <executable> [args...]: becomes the executable, debugged by our parent (session/loading.m).
// The app's DYLD_ variables, which would apply to this Mac program too, come as SIMBOX_DYLD_ ones.
#include <crt_externs.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ptrace.h>
#include <unistd.h>

extern int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const parameters[], char **error);

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: simbox <sandbox profile> <executable> [args...]\n");
    return 2;
  }
  bool debugged = !strcmp(argv[1], "--debugged");
  if (debugged && (ptrace(PT_TRACE_ME, 0, 0, 0) || ptrace(PT_SIGEXC, 0, 0, 0))) {
    perror("ptrace");
    return 126;
  }
  char *error = NULL;
  const char *const none[] = { NULL };
  if (!debugged && sandbox_init_with_parameters(argv[1], 0, none, &error)) {
    fprintf(stderr, "simrun: the sandbox profile was refused, so the app isn't run: %s\n", error);
    return 126;
  }
  char **env = *_NSGetEnviron();
  for (char **e = env; *e; e++) {
    if (!strncmp(*e, "SIMBOX_DYLD_", 12)) {
      *e += 7;
    }
  }
  execve(argv[2], argv + 2, env);
  perror(argv[2]);
  return 126;
}
