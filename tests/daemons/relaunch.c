// relaunch — kills storekitd again and again while asking for its services, and checks that the rights a client has to
// them stay good: each service's port must come through every relaunch of the daemon (docs/simns.md). Every other time it
// dies before it checks in, and a message alone must bring it back.
#include <mach/mach.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

enum { PROC_PPID_ONLY = 6, PROC_PIDT_SHORTBSDINFO = 13 };   // bootstrap.h and libproc.h, which the simulator's SDK lacks
extern mach_port_t bootstrap_port;
kern_return_t bootstrap_look_up(mach_port_t, const char *, mach_port_t *);
int proc_listpids(uint32_t type, uint32_t typeinfo, void *buffer, int buffersize);
int proc_pidinfo(int pid, int flavor, uint64_t arg, void *buffer, int buffersize);
int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

static const char *kServices[] = { "com.apple.storekitd", "com.apple.storekit.configuration.xpc", "com.apple.aps.storekitservice" };
enum { kCount = sizeof kServices / sizeof *kServices };

static dev_t gRuntime;   // the volume of this program's runtime: SkyRoom has a simns for each

static pid_t child(pid_t parent, const char *name) {
  pid_t all[4096];
  int n = proc_listpids(PROC_PPID_ONLY, parent, all, sizeof all) / (int)sizeof *all;
  for (int i = 0; i < n; i++) {
    char path[4096] = "";
    proc_pidpath(all[i], path, sizeof path);
    if (!strrchr(path, '/') || strcmp(strrchr(path, '/') + 1, name)) {
      continue;
    }
    struct stat st;
    pid_t found = !strcmp(name, "simns") ? child(all[i], "storekitd") : !stat(path, &st) && st.st_dev == gRuntime ? all[i] : 0;
    if (found) {
      return found;
    }
  }
  return 0;
}

static pid_t find_storekitd(void) {   // of SkyRoom, whose child or grandchild this is
  pid_t found = 0;
  for (pid_t p = getpid(); p > 1 && !found; ) {
    uint32_t info[16] = {0};   // proc_bsdshortinfo: pid, parent...
    proc_pidinfo(p, PROC_PIDT_SHORTBSDINFO, 0, info, sizeof info);
    p = (pid_t)info[1];
    found = p > 1 ? child(p, "simns") : 0;   // launchd has those of SkyRooms that have crashed
  }
  return found;
}

int main(void) {
  mach_port_t port[kCount], again;
  for (int i = 0; i < kCount; i++) {
    if (bootstrap_look_up(bootstrap_port, kServices[i], &port[i])) {
      printf("no %s\n", kServices[i]);
      return 1;
    }
  }
  struct stat st;
  stat(getenv("SIMULATOR_ROOT"), &st);
  gRuntime = st.st_dev;
  pid_t storekitd = 0;
  for (int round = 1; round <= 12; round++) {
    pid_t before = storekitd;
    int early = round % 2;
    mach_msg_header_t ask = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof ask, .msgh_remote_port = port[round % kCount] };
    mach_msg(&ask, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof ask, 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL);   // starts it
    for (int t = 0; t < 500 && (!storekitd || storekitd == before); t++) {
      usleep(10000);
      storekitd = find_storekitd();
    }
    usleep(early ? 0 : 300000);   // it has checked in by then
    if (!storekitd || storekitd == before || kill(storekitd, SIGKILL)) {
      printf("round %d: storekitd (pid %d) didn't come back\n", round, before);
      return 1;
    }
    for (int t = 0; !early && t < 2000; t++) {
      if (bootstrap_look_up(bootstrap_port, kServices[t % kCount], &again) == KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), again);
      }
    }
    for (int t = 0; t < 500 && !kill(storekitd, 0); t++) {   // it could still take the next message
      usleep(10000);
    }
    for (int i = 0; i < kCount; i++) {
      mach_port_type_t type = 0;
      if (mach_port_type(mach_task_self(), port[i], &type) || !(type & MACH_PORT_TYPE_SEND)) {
        printf("round %d: the right to %s is dead\n", round, kServices[i]);
        return 1;
      }
    }
  }
  printf("ok\n");
  return 0;
}
