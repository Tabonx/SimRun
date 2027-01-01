// debugger <pid> attach|breakpoint: holds a process as lldb does, until its standard input ends. Then lets it go on and sees it end
// (tests/checks/held.sh).
#include <mach/mach.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ptrace.h>
#include <sys/wait.h>
#include <unistd.h>

int main(int argc, char **argv) {
  pid_t pid = argc == 3 ? atoi(argv[1]) : 0;
  int status;
  char end;
  if (pid <= 0 || ptrace(PT_ATTACH, pid, NULL, 0) || waitpid(pid, &status, WUNTRACED) != pid) {
    perror("debugger");
    return 1;
  }
  mach_port_t task = MACH_PORT_NULL;
  if (!strcmp(argv[2], "breakpoint") &&   // the system takes the process for a running one
      (task_for_pid(mach_task_self(), pid, &task) || task_suspend(task) || ptrace(PT_CONTINUE, pid, (caddr_t)1, 0))) {
    perror("debugger");
    return 1;
  }
  puts("held");
  fflush(stdout);
  read(0, &end, 1);
  if (task) {
    task_resume(task);
  }
  do {
    ptrace(PT_CONTINUE, pid, (caddr_t)1, 0);
  } while (waitpid(pid, &status, 0) == pid && WIFSTOPPED(status));
  return 0;
}
