// spawntest — SpawnLoadingFast when simbox is slow to become the program (docs/launch.md). A pid that is told before that lets
// runningboardd suspend the process in the middle of exec, and then the kernel stops everyone who asks for it, such as ps.
//   spawntest          the test
//   spawntest quick    starts a program without delay, as another SkyRoom would
//   spawntest --debugged <program> [args...]   simbox, which takes SPAWNTEST_DELAY seconds
#include "loading.h"
#include <errno.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ptrace.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;
extern int pid_suspend(int pid), pid_resume(int pid);

static char gSelf[4096];
static _Atomic int gFailed;

static void check(int good, const char *what) {
  printf("%s  %s\n", good ? "ok  " : "FAIL", what);
  gFailed |= !good;
}
static double now(void) {
  return clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e9;
}
static int ends(pid_t pid, double seconds, int *status) {
  for (double until = now() + seconds; now() < until; usleep(10000)) {
    if (waitpid(pid, status, WNOHANG) == pid && !WIFSTOPPED(*status)) {
      return 1;
    }
  }
  return 0;
}
static int ps_answers(void) {
  pid_t ps;
  int status = -1;
  posix_spawn_file_actions_t quiet;
  posix_spawn_file_actions_init(&quiet);
  posix_spawn_file_actions_addopen(&quiet, 1, "/dev/null", 1, 0);
  posix_spawn(&ps, "/bin/ps", &quiet, NULL, (char *[]){ "ps", "-axo", "pid,stat,command", NULL }, environ);
  return ends(ps, 10, &status) && !status;
}
static int start(pid_t *pid, char *const argv[]) {
  posix_spawnattr_t attributes;
  posix_spawnattr_init(&attributes);
  int error = SpawnLoadingFast(pid, gSelf, NULL, &attributes, argv, environ);
  posix_spawnattr_destroy(&attributes);
  return error;
}

static void *suspend(void *told) {   // as soon as anyone can know the pid, as runningboardd
  volatile pid_t *pid = told;
  while (!*pid) {
  }
  check(!pid_suspend(*pid), "a process can be suspended as soon as its pid is told");
  return NULL;
}
static void survives_suspension(const char *delay, double least, double most) {
  setenv("SPAWNTEST_DELAY", delay, 1);
  printf("simbox takes %s s\n", delay);
  static pid_t pid;
  pid = 0;
  pthread_t suspender;
  pthread_create(&suspender, NULL, suspend, &pid);
  double before = now();
  int error = start(&pid, (char *[]){ gSelf, "sleep", NULL });
  double took = now() - before;
  pthread_join(suspender, NULL);
  if (error) {
    printf("FAIL  it doesn't start: %s\n", strerror(error));
    exit(1);
  }
  check(took >= least && took < most, "the start takes as long as it may");
  check(ps_answers(), "ps answers");
  check(!pid_resume(pid), "it goes on");
  kill(pid, SIGKILL);
  int status;
  check(ends(pid, 5, &status) && WTERMSIG(status) == SIGKILL, "and can be ended");
}

static void *trap(void *pid) {
  start(pid, (char *[]){ gSelf, "trap", NULL });
  return NULL;
}

int main(int argc, char **argv) {
  uint32_t size = sizeof gSelf;
  _NSGetExecutablePath(gSelf, &size);
  if (argc > 2 && !strcmp(argv[1], "--debugged")) {
    ptrace(PT_TRACE_ME, 0, 0, 0);
    ptrace(PT_SIGEXC, 0, 0, 0);
    usleep((useconds_t)(atof(getenv("SPAWNTEST_DELAY") ?: "0") * 1e6));
    execv(argv[2], argv + 2);
    return 126;
  }
  if (argc > 1 && !strcmp(argv[1], "sleep")) {
    return (int)sleep(60);
  }
  if (argc > 1 && !strcmp(argv[1], "trap")) {
    __builtin_trap();
  }
  static pid_t pid;
  int status = 0;
  if (argc > 1 && !strcmp(argv[1], "quick")) {
    unsetenv("SPAWNTEST_DELAY");
    int error = start(&pid, (char *[]){ gSelf, "sleep", NULL });
    kill(pid, SIGKILL);
    return error || !ends(pid, 5, &status);
  }
  setvbuf(stdout, NULL, _IOLBF, 0);
  survives_suspension("0", 0, 4);

  pid_t missing = -1;
  double asked = now();
  check(start(&missing, (char *[]){ "/no/such/program", NULL }) == ENOENT && now() - asked < 2, "a program that isn't there fails at once");
  check(!missing, "and has no pid");

  survives_suspension("8", 5, 8);

  pthread_t slow;
  pthread_create(&slow, NULL, trap, &pid);
  usleep(500000);
  pid_t other;
  double before = now();
  posix_spawn(&other, gSelf, NULL, NULL, (char *[]){ gSelf, "quick", NULL }, environ);
  check(ends(other, 10, &status) && !status && now() - before < 4, "another SkyRoom doesn't wait for this one's slow start");
  check(!pid, "whose pid isn't told yet");
  pthread_join(slow, NULL);
  check(ends(pid, 10, &status) && WIFSIGNALED(status) && WTERMSIG(status) == SIGTRAP, "a program started without simbox crashes by itself, not in our debugger");
  return gFailed;
}
