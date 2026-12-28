// The runtime's LaunchDaemons/LaunchAgents plists map MachServices -> program. For allow-listed labels, the first
// lookup of one of those names pre-creates the port (callers get a send right at once; messages queue), and spawns
// the daemon with our namespace as its bootstrap; its check-in then receives the queued receive right.
#include "simns.h"
#include "loading.h"
#include <dispatch/dispatch.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/wait.h>
#include <signal.h>
#include <dirent.h>
#include <CoreFoundation/CoreFoundation.h>

static mach_port_t gReturned;   // in gIdle: port-destroyed notifications (a daemon's service port coming back)
static mach_port_t gIdle;       // port set, watched by idle_watch: gReturned, and service ports of daemons that aren't running
typedef struct daemon daemon_t;
struct daemon {
  char *label;
  char **argv;
  char **env;
  char **services;
  int nservices;
  ns_t *ns;     // where its services are, and what it has as its bootstrap
  pid_t pid;
  struct daemon *next;
};
static daemon_t *gDaemons;
static char *gRoot;

// SpringBoard's daemons (docs/springboard.md): they are missing for an app, whose frameworks would use them, and found
// by SpringBoard and what runs beside it, and from then on by the daemons that all apps share.
static int listed(const char *const *list, const char *name) {
  while (*list && strcmp(*list, name)) {
    list++;
  }
  return *list != NULL;
}
static const char *const kShellDaemons[] = {
  "com.apple.lsd", "com.apple.mobile.installd", "com.apple.runningboardd", "com.apple.containermanagerd.system",
  "com.apple.systemstatusd", "com.apple.iconservices.iconservicesagent", NULL,
};
static const char *const kShell[] = { "SpringBoard", "tccd", "usernotificationsd", "liveactivitiesd", "chronod", "linkd", "runningboardd", NULL };

int is_shell(const char *name) {
  return listed(kShell, name);
}

static int allowed(const char *label) {
  const char *list = getenv("SIMNS_DAEMONS");
  if (!list) {
    list = "com.apple.notifyd,com.apple.trustd,com.apple.securityd,com.apple.cfprefsd.xpc.daemon,com.apple.cfprefsd.xpc.agent,"
                    "com.apple.containermanagerd,com.apple.nsurlsessiond,com.apple.geod,com.apple.audio.systemsoundserver-simd,"
                    "com.apple.ids_simd,com.apple.nanoregistryd,com.apple.FileCoordination,com.apple.locationd,"
                    "com.apple.storekitd,com.apple.contactsd,com.apple.assetsd,com.apple.webinspectord,com.apple.sharingd,com.apple.TextInput.kbd,com.apple.configd_sim";
  }
  if (!strcmp(list, "none")) {
    return 0;
  }
  size_t n = strlen(label);
  for (const char *p = list; (p = strstr(p, label)); p += n) {
    if ((p == list || p[-1] == ',') && (p[n] == 0 || p[n] == ',')) {
      return 1;
    }
  }
  return 0;
}
// SIMNS_DAEMON_INSERT ("label=lib[:lib],label=lib"): the libraries a daemon gets as its DYLD_INSERT_LIBRARIES, or NULL
static char *daemon_insert(const char *label) {
  const char *list = getenv("SIMNS_DAEMON_INSERT");
  size_t n = strlen(label);
  for (const char *p = list; p && *p; p = strchr(p, ',') ? strchr(p, ',') + 1 : NULL) {
    if (!strncmp(p, label, n) && p[n] == '=') {
      const char *v = p + n + 1, *end = strchr(v, ',');
      char *out;
      asprintf(&out, "DYLD_INSERT_LIBRARIES=%.*s", (int)(end ? end - v : strlen(v)), v);
      return out;
    }
  }
  return NULL;
}
// An older runtime's securityd can't read a newer one's database and marks it corrupt: a home for each runtime
static char *securityd_home(void) {
  const char *home = getenv("CFFIXED_USER_HOME"), *build = getenv("SIMULATOR_RUNTIME_BUILD_VERSION");
  if (!home || !build) {
    return NULL;
  }
  char *var;
  asprintf(&var, "CFFIXED_USER_HOME=%s/Library/SimRun/securityd/%s/Library/Keychains", home, build);
  char *dir = strchr(var, '=') + 1;
  mkpath_np(dir, 0700);
  dir[strlen(dir) - strlen("/Library/Keychains")] = 0;
  return var;
}
static char *cfstr(CFTypeRef v) {
  if (!v || CFGetTypeID(v) != CFStringGetTypeID()) {
    return NULL;
  }
  char buf[2048];
  return CFStringGetCString(v, buf, sizeof buf, kCFStringEncodingUTF8) ? strdup(buf) : NULL;
}
static void load_plist(const char *path) {
  CFURLRef u = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), false);
  CFReadStreamRef rs = CFReadStreamCreateWithFile(NULL, u);
  CFRelease(u);
  if (!rs || !CFReadStreamOpen(rs)) {
    if (rs) {
      CFRelease(rs);
    }
    return;
  }
  CFPropertyListRef pl = CFPropertyListCreateWithStream(NULL, rs, 0, 0, NULL, NULL);
  CFReadStreamClose(rs);
  CFRelease(rs);
  if (!pl || CFGetTypeID(pl) != CFDictionaryGetTypeID()) {
    if (pl) {
      CFRelease(pl);
    }
    return;
  }
  char *label = cfstr(CFDictionaryGetValue(pl, CFSTR("Label")));
  CFDictionaryRef ms = CFDictionaryGetValue(pl, CFSTR("MachServices"));
  CFArrayRef args = CFDictionaryGetValue(pl, CFSTR("ProgramArguments"));
  char *prog = cfstr(CFDictionaryGetValue(pl, CFSTR("Program")));
  if (label && (allowed(label) || listed(kShellDaemons, label)) && ms && CFGetTypeID(ms) == CFDictionaryGetTypeID() && (args || prog)) {
    daemon_t *d = calloc(1, sizeof *d);
    d->label = label;
    CFIndex na = args ? CFArrayGetCount(args) : 0;
    d->argv = calloc(na + 2, sizeof(char *));
    for (CFIndex i = 0; i < na; i++) {
      d->argv[i] = cfstr(CFArrayGetValueAtIndex(args, i));
    }
    if (prog) {
      if (!na) {
        d->argv[0] = prog;
      } else {
        d->argv[0] = prog;
      }
    }
    if (d->argv[0] && d->argv[0][0] == '/') {   // rebase into the runtime root
      char full[2048];
      snprintf(full, sizeof full, "%s%s", gRoot, d->argv[0]);
      if (access(full, X_OK) == 0) {
        d->argv[0] = strdup(full);
      }
    }
    CFIndex ns = CFDictionaryGetCount(ms);
    const void **keys = calloc(ns, sizeof(void *));
    CFDictionaryGetKeysAndValues(ms, keys, NULL);
    d->services = calloc(ns, sizeof(char *));
    for (CFIndex i = 0; i < ns; i++) {
      char *service = cfstr(keys[i]);
      // sharingd is for share sheets: every app with a text field looks up another service of its
      if (service && (strcmp(label, "com.apple.sharingd") || !strcmp(service, "com.apple.sharing.sharesheet"))) {
        d->services[d->nservices++] = service;
      } else {
        free(service);
      }
    }
    free(keys);
    CFDictionaryRef ev = CFDictionaryGetValue(pl, CFSTR("EnvironmentVariables"));
    CFIndex ne = ev && CFGetTypeID(ev) == CFDictionaryGetTypeID() ? CFDictionaryGetCount(ev) : 0;
    d->env = calloc(ne + 1, sizeof(char *));
    if (ne) {
      const void **k = calloc(ne, sizeof(void *)), **v = calloc(ne, sizeof(void *));
      CFDictionaryGetKeysAndValues(ev, k, v);
      for (CFIndex i = 0; i < ne; i++) {
        char *a = cfstr(k[i]), *b = cfstr(v[i]);
        if (a && b) {
          asprintf(&d->env[i], "%s=%s", a, b);
        }
      }
      free(k);
      free(v);
    }
    d->ns = &gGlobal;
    d->next = gDaemons;
    gDaemons = d;
  } else {
    free(label);
  }
  CFRelease(pl);
}
static daemon_t *daemon_in(ns_t *n, const char *name) {
  for (daemon_t *d = gDaemons; d; d = d->next) {
    for (int i = 0; d->ns == n && i < d->nservices; i++) {
      if (!strcmp(d->services[i], name)) {
        return d;
      }
    }
  }
  return NULL;
}

int daemon_hidden(ns_t *n, const char *name, const char *who, pid_t pid) {
  daemon_t *d = daemon_in(&gGlobal, name);
  static int shell;   // SpringBoard has run here
  int hidden = 0;
  if (d && listed(kShellDaemons, d->label)) {
    int asks = is_shell(who) || job_with_pid(n, pid);
    shell |= asks;
    hidden = !asks && (n != &gGlobal || !shell);
  }
  // for locationd geod would load 50 MB of maps into each data directory; it gives locations without them
  hidden |= d && !strcmp(d->label, "com.apple.geod") && !strcmp(who, "locationd");
  return hidden;
}

void daemon_checkin(ns_t *n, const char *name, mach_port_t r) {
  if (daemon_in(n, name)) {
    mach_port_move_member(mach_task_self(), r, MACH_PORT_NULL);   // out of gIdle, if it was waiting there
    mach_port_t prev = MACH_PORT_NULL;
    mach_port_request_notification(mach_task_self(), r, MACH_NOTIFY_PORT_DESTROYED, 0, gReturned, MACH_MSG_TYPE_MAKE_SEND_ONCE, &prev);
    if (prev) {
      mach_port_deallocate(mach_task_self(), prev);
    }
  }
}
// Daemons that keep something for each app where apps have a container for each profile. One of its own starts for a
// container that has a file `on` in its directory (made by `simrun store use`), which is its home; the others share one.
// A directory is of one runtime: another's daemon can't read its databases.
static const struct {
  const char *label, *directory;
} kContainerDaemons[] = {
  { "com.apple.storekitd", "Library/SimRun/StoreKit" },
};
static char *container_home(const daemon_t *d, const ns_t *n) {   // NULL: it has none there
  for (size_t i = 0; n->home && i < sizeof kContainerDaemons / sizeof *kContainerDaemons; i++) {
    if (!strcmp(d->label, kContainerDaemons[i].label)) {
      char *home, *on;
      asprintf(&home, "%s/%s/%s", n->home, kContainerDaemons[i].directory, getenv("SIMULATOR_RUNTIME_BUILD_VERSION") ?: "");
      asprintf(&on, "%s/on", home);
      int missing = access(on, F_OK);
      free(on);
      if (!missing) {
        return home;
      }
      free(home);
    }
  }
  return NULL;
}
static daemon_t *daemon_for(ns_t *n, const char *name) {
  daemon_t *shared = daemon_in(&gGlobal, name);
  ns_t *c = n->home ? n : n->outer;
  char *home = shared && c ? container_home(shared, c) : NULL;
  if (!home) {
    return shared;
  }
  free(home);
  daemon_t *own = daemon_in(c, name);
  if (!own) {
    own = malloc(sizeof *own);
    *own = *shared;
    own->ns = c;
    own->pid = 0;
    own->next = gDaemons;
    gDaemons = own;
  }
  return own;
}
static pthread_mutex_t gDaemonLock = PTHREAD_MUTEX_INITIALIZER;   // gDaemons, which only serve changes, and their ports that come back
static volatile int gStopping;

// The service ports of a daemon that dies come back (MACH_NOTIFY_PORT_DESTROYED carries the receive right): keep each,
// with its queued messages, for the next one.
static void port_returned(mach_port_t p) {
  daemon_t *d = NULL;
  pthread_mutex_lock(&gLock);
  for (daemon_t *i = gStopping ? NULL : gDaemons; i && !d; i = i->next) {
    for (entry_t *e = i->ns->entries; e; e = e->next) {
      if (e->send == p && (d = daemon_in(i->ns, e->name))) {
        e->recv = p;
        L("%s exited; %s kept, relaunch on demand", d->label, e->name);
        break;
      }
    }
  }
  pthread_mutex_unlock(&gLock);
  if (!d) {
    mach_port_mod_refs(mach_task_self(), p, MACH_PORT_RIGHT_RECEIVE, -1);
  }
}
static void take_returned_ports(void) {   // caller holds gDaemonLock
  union {
    mach_port_destroyed_notification_t m;
    char buf[256];
  } u;
  while (mach_msg(&u.m.not_header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof u, gReturned, 0, 0) == KERN_SUCCESS) {
    if (u.m.not_header.msgh_id == MACH_NOTIFY_PORT_DESTROYED) {
      port_returned(u.m.not_port.name);
    } else {
      mach_msg_destroy(&u.m.not_header);
    }
  }
}

// Reaps first: a process that died is a zombie until then, on which kill(pid, 0) succeeds. waitpid() also returns one that
// SpawnLoadingFast has stopped.
static int runs(pid_t pid) {
  int status = 0;
  return (waitpid(pid, &status, WNOHANG) != pid || WIFSTOPPED(status)) && !kill(pid, 0);
}
static int daemon_runs(daemon_t *d) {
  if (d->pid > 0 && !runs(d->pid)) {
    d->pid = 0;
  }
  return d->pid > 0;
}
// From now on a message to a daemon that has exited calls for it again: to a port that came back, or one it never checked in.
static void daemon_exited(pid_t pid) {
  waitpid(pid, NULL, 0);   // told while it still exits
  pthread_mutex_lock(&gDaemonLock);
  take_returned_ports();
  pthread_mutex_lock(&gLock);
  for (daemon_t *d = gStopping ? NULL : gDaemons; d; d = d->next) {
    for (entry_t *e = daemon_runs(d) ? NULL : d->ns->entries; e; e = e->next) {
      if (e->recv && daemon_in(d->ns, e->name) == d) {
        mach_port_move_member(mach_task_self(), e->recv, gIdle);
      }
    }
  }
  pthread_mutex_unlock(&gLock);
  pthread_mutex_unlock(&gDaemonLock);
}
static char *variable(const char *name, const char *value) {
  char *out;
  asprintf(&out, "%s=%s", name, value);
  return out;
}
static void launch_daemon(daemon_t *d, const char *name) {   // caller holds gDaemonLock
  // the ports of the one before, which clients still have: all of them came back before it could be reaped
  take_returned_ports();
  pthread_mutex_lock(&gLock);
  for (int i = 0; i < d->nservices; i++) {
    declare(d->ns, d->services[i]);
  }
  pthread_mutex_unlock(&gLock);
  int nb = 0;
  while (gChildEnv[nb]) {
    nb++;
  }
  int ne = 0;
  while (d->env[ne]) {
    ne++;
  }
  char **env = calloc(nb + ne + 6, sizeof(char *));
  char *own[3] = {0};
  char *home = container_home(d, d->ns);
  if (home) {
    own[0] = variable("CFFIXED_USER_HOME", home);
    own[1] = variable("HOME", home);
    own[2] = variable("SIMRUN_CONTAINER", d->ns->home);
    free(home);
  } else if (!strcmp(d->label, "com.apple.securityd")) {
    own[0] = securityd_home();
  }
  int k = 0;
  while (k < 3 && own[k]) {
    env[k] = own[k];
    k++;
  }
  int set = k;
  for (int i = 0; i < nb; i++) {
    int j = 0;
    while (j < set && strncmp(env[j], gChildEnv[i], strcspn(env[j], "=") + 1)) {
      j++;
    }
    if (j == set) {
      env[k++] = gChildEnv[i];
    }
  }
  for (int i = 0; i < ne; i++) {
    env[k++] = d->env[i];
  }
  char svc[300];
  snprintf(svc, sizeof svc, "XPC_SERVICE_NAME=%s", d->label);
  env[k++] = svc;
  char *insert = daemon_insert(d->label);
  if (insert) {
    env[k++] = insert;
  }
  posix_spawnattr_t attr;
  posix_spawnattr_init(&attr);
  posix_spawnattr_setspecialport_np(&attr, d->ns->port, TASK_BOOTSTRAP_PORT);
  posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);   // stdio only (not our log)
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  for (int i = 0; i < 3; i++) {
    posix_spawn_file_actions_addinherit_np(&fa, i);
  }
  int r = SpawnLoadingFast(&d->pid, getenv("SIMNS_SIMBOX"), &fa, &attr, d->argv, env);
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&attr);
  free(env);
  free(insert);
  for (int i = 0; i < 3; i++) {
    free(own[i]);
  }
  if (r) {
    L("spawn daemon %s failed: %s", d->label, strerror(r));
    d->pid = 0;
  } else {
    L("launched %s (pid %d) for %s%s%s", d->label, d->pid, name, d->ns->home ? " in " : "", d->ns->home ?: "");
    pid_t pid = d->pid;
    dispatch_source_t exit = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, dispatch_get_global_queue(0, 0));
    dispatch_source_set_event_handler(exit, ^{
      daemon_exited(pid);
      dispatch_source_cancel(exit);
      dispatch_release(exit);
    });
    dispatch_resume(exit);
  }
}
// Where to look `name` up for who asks in `n`: if it belongs to an allow-listed daemon, where that daemon is, and it is
// spawned with its ports declared if it isn't running.
ns_t *ensure_daemon(ns_t *n, const char *name) {
  pthread_mutex_lock(&gDaemonLock);
  daemon_t *d = gStopping ? NULL : daemon_for(n, name);
  if (d && !daemon_runs(d)) {
    launch_daemon(d, name);
  }
  pthread_mutex_unlock(&gDaemonLock);
  return d ? d->ns : n;
}
// A message waits in a port of a daemon that has exited: launches it again.
static void wake_daemon(mach_port_t port) {   // caller holds gDaemonLock
  mach_port_status_t st;
  mach_msg_type_number_t count = MACH_PORT_RECEIVE_STATUS_COUNT;
  if (mach_port_get_attributes(mach_task_self(), port, MACH_PORT_RECEIVE_STATUS, (mach_port_info_t)&st, &count) || !st.mps_msgcount) {
    return;
  }
  for (daemon_t *d = gDaemons; d && !gStopping; d = d->next) {
    entry_t *e = d->ns->entries;
    while (e && (e->recv != port || !daemon_in(d->ns, e->name))) {
      e = e->next;
    }
    if (!e) {
      continue;
    }
    mach_port_move_member(mach_task_self(), port, MACH_PORT_NULL);
    d = daemon_in(d->ns, e->name);
    char *home = d->ns->home ? container_home(d, d->ns) : NULL;
    if (d->ns->home && !home) {   // it is off: who has the port finds the shared one
      mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
      e->recv = MACH_PORT_NULL;
      return;
    }
    free(home);
    if (!daemon_runs(d)) {
      launch_daemon(d, e->name);
    }
    return;
  }
}

// Waits for ports that come back, and for a message on any that has.
static void *idle_watch(void *arg) {
  mach_port_t me = mach_task_self();
  for (;;) {
    mach_msg_header_t h;   // too small on purpose: the message stays queued, for the daemon or take_returned_ports
    kern_return_t kr = mach_msg(&h, MACH_RCV_MSG | MACH_RCV_LARGE, 0, sizeof h, gIdle, 0, 0);
    if (kr != MACH_RCV_TOO_LARGE) {
      L("idle watch: mach_msg %x", kr);
      usleep(100000);
      continue;
    }
    pthread_mutex_lock(&gDaemonLock);
    take_returned_ports();
    mach_port_name_array_t members = NULL;
    mach_msg_type_number_t count = 0;
    if (mach_port_get_set_status(me, gIdle, &members, &count) == KERN_SUCCESS) {
      for (mach_msg_type_number_t i = 0; i < count; i++) {
        if (members[i] != gReturned) {
          wake_daemon(members[i]);
        }
      }
      vm_deallocate(me, (vm_address_t)members, count * sizeof *members);
    }
    pthread_mutex_unlock(&gDaemonLock);
  }
  return NULL;
}
// Daemons may ignore or defer SIGTERM (like launchd's ExitTimeOut): give them a moment, then SIGKILL.
void stop_daemons(void) {
  gStopping = 1;
  int alive = 0;
  for (daemon_t *d = gDaemons; d; d = d->next) {
    if (d->pid > 0 && kill(d->pid, SIGTERM) == 0) {
      alive++;
    }
  }
  for (int t = 0; alive && t < 20; t++) {
    usleep(50000);
    alive = 0;
    for (daemon_t *d = gDaemons; d; d = d->next) {
      if (d->pid > 0) {
        if (!runs(d->pid)) {
          d->pid = 0;
        } else {
          alive++;
        }
      }
    }
  }
  for (daemon_t *d = gDaemons; d; d = d->next) {
    if (d->pid > 0) {
      kill(d->pid, SIGKILL);
      d->pid = 0;
    }
  }
}
// Daemons stopped when the last app goes away. systemsoundserver-simd keeps the Mac's audio output running (and with it
// coreaudiod's assertion against idle sleep) from its first sound until it exits, as sim CoreAudio does in any process
// that has played sound; Simulator.app ends that at shutdown, a shared simns only when SimRun quits. A later app's
// first system sound brings it back (its service port returns to us).
static const char *kStopWhenIdle[] = { "com.apple.audio.systemsoundserver-simd", NULL };
void *stop_idle_daemons(void *arg) {
  pid_t pids[8];
  int n = 0;
  pthread_mutex_lock(&gDaemonLock);
  for (daemon_t *d = gDaemons; d && n < 8; d = d->next) {
    for (const char **l = kStopWhenIdle; *l; l++) {
      if (!strcmp(d->label, *l) && daemon_runs(d) && kill(d->pid, SIGTERM) == 0) {
        L("no apps: stopping %s (pid %d)", d->label, d->pid);
        pids[n++] = d->pid;
      }
    }
  }
  pthread_mutex_unlock(&gDaemonLock);
  for (int t = 0; n && t < 20; t++) {   // a moment to exit, then SIGKILL (as stop_daemons)
    usleep(50000);
    int alive = 0;
    for (int i = 0; i < n; i++) {
      if (pids[i] && runs(pids[i])) {
        alive++;
      } else {
        pids[i] = 0;
      }
    }
    if (!alive) {
      n = 0;
    }
  }
  for (int i = 0; i < n; i++) {
    if (pids[i]) {
      kill(pids[i], SIGKILL);
    }
  }
  return NULL;
}

void daemons_leave(ns_t *c) {
  pthread_mutex_lock(&gDaemonLock);
  for (daemon_t **p = &gDaemons, *d; (d = *p);) {
    if (d->ns != c) {
      p = &d->next;
      continue;
    }
    *p = d->next;
    if (daemon_runs(d)) {
      kill(d->pid, SIGKILL);
      waitpid(d->pid, NULL, 0);
    }
    free(d);
  }
  pthread_mutex_unlock(&gDaemonLock);
}

void load_daemons(void) {
  gRoot = getenv("SIMULATOR_ROOT") ? getenv("SIMULATOR_ROOT") : "";
  const char *dirs[] = { "/System/Library/LaunchDaemons", "/System/Library/LaunchAgents" };
  for (int i = 0; i < 2; i++) {
    char dir[1024];
    snprintf(dir, sizeof dir, "%s%s", gRoot, dirs[i]);
    DIR *dp = opendir(dir);
    if (!dp) {
      continue;
    }
    struct dirent *de;
    while ((de = readdir(dp))) {
      size_t l = strlen(de->d_name);
      if (l > 6 && !strcmp(de->d_name + l - 6, ".plist")) {
        char f[2048];
        snprintf(f, sizeof f, "%s/%s", dir, de->d_name);
        load_plist(f);
      }
    }
    closedir(dp);
  }
  for (daemon_t *d = gDaemons; d; d = d->next) {
    L("on-demand daemon %s (%s, %d services)", d->label, d->argv[0], d->nservices);
  }
  mach_port_t me = mach_task_self();
  mach_port_allocate(me, MACH_PORT_RIGHT_RECEIVE, &gReturned);
  mach_port_allocate(me, MACH_PORT_RIGHT_PORT_SET, &gIdle);
  mach_port_move_member(me, gReturned, gIdle);
  pthread_t idle;
  pthread_create(&idle, NULL, idle_watch, NULL);
}
