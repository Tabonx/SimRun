// simns — minimal launchd_sim replacement (SIM platform). SimRun runs it as `simns --serve`.
// Serves the launchd XPC-pipe protocol on namespace ports that become the apps' TASK_BOOTSTRAP_PORT.
// Sim libxpc only checks that XPC_SIMULATOR_LAUNCHD_NAME is set and then uses the bootstrap special port.
//   request: msgh_id 0x40000000|routine (wants reply) / 0x10000000|routine, body = serialized xpc dictionary
//   routines: 204 register {name,port}  206 check_in {name}->{port:recv}  207 look_up {name}->{port}  712 attrs {pid} (none)
//             403/406 event publisher (notifyd)   804 endpoint lookup {name}->{port}   805 listener check-in {name}->{port:recv}
// Control port (simns_proto.h): SimRun registers names (host-side sim2host services) and makes per-app namespaces.
// Env: SIMNS_SIMBOX (the path of simbox, by way of which daemons start: loading.h), SIMNS_HOST_SLOT (mach_ports_lookup slot of SimRun's port; simns sends SIMNS_MSG_HELLO with the control port
//      there and waits for SIMNS_MSG_READY), SIMNS_LOG, SIMNS_QUIET.
#include "simns_proto.h"
#include "loading.h"
#include <xpc/xpc.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/wait.h>
#include <signal.h>
#include <errno.h>
#include <dirent.h>
#include <CoreFoundation/CoreFoundation.h>
#include <sys/event.h>
#include <uuid/uuid.h>
static inline pid_t audit_token_to_pid(audit_token_t t) {
  return (pid_t)t.val[5];
}

extern int xpc_receive_mach_msg(void *dmsg, void *a, void *b, void *c, xpc_object_t *out);
extern void *dispatch_mach_msg_create(mach_msg_header_t *msg, size_t size, void *destructor, mach_msg_header_t **ptr);
extern int xpc_pipe_routine_reply(xpc_object_t reply);
extern void xpc_dictionary_set_mach_send(xpc_object_t, const char *, mach_port_t);
extern void xpc_dictionary_set_mach_recv(xpc_object_t, const char *, mach_port_t);
extern mach_port_t xpc_dictionary_copy_mach_send(xpc_object_t, const char *);
extern int posix_spawnattr_setspecialport_np(posix_spawnattr_t *, mach_port_t, int);
extern int proc_name(int pid, void *buf, uint32_t size);
extern int proc_pidpath(int pid, void *buf, uint32_t size);
typedef void *xpc_pipe_t;
extern xpc_pipe_t xpc_pipe_create_from_port(mach_port_t, uint32_t);
extern int xpc_pipe_simpleroutine(xpc_pipe_t, xpc_object_t);
extern char **environ;

typedef struct entry {
  char *name;
  mach_port_t send, recv;
  uint32_t flags;
  unsigned lookups;
  struct entry *next;
} entry_t;
// A namespace = one bootstrap port with its own registrations. The global one (gNS) holds daemons, host services and
// the control port; each app launched by a shared server gets a private one layered on top (lookups fall back to global),
// so per-app check-ins such as the in-process com.apple.CARenderServer never leak between apps. Between the two is that of
// the app's data container, with the daemons the container has to itself (kContainerDaemons).
typedef struct ns {
  mach_port_t port;
  entry_t *entries;
  pid_t pids[64];         // who asked here, the app first
  struct ns *outer;       // where to look next
  char *home;             // a container's: its path
  int apps;               // a container's: how many namespaces are in it
  struct ns *next;
} ns_t;
static ns_t gGlobal, *gApps, *gContainers;
static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static mach_port_t gNS, gCtl, gSet;
static mach_port_t gReturned;   // in gIdle: port-destroyed notifications (a daemon's service port coming back)
static mach_port_t gIdle;       // port set, watched by idle_watch: gReturned, and service ports of daemons that aren't running
static FILE *gLog;
static int gQuiet;
static volatile int gReady;

static void L(const char *fmt, ...) {
  char buf[1024];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof buf, fmt, ap);
  va_end(ap);
  if (!gQuiet) {
    fprintf(stderr, "[simns] %s\n", buf);
  }
  if (gLog) {
    fprintf(gLog, "%s\n", buf);
    fflush(gLog);
  }
}
static entry_t *find(ns_t *n, const char *name) {
  for (entry_t *e = n->entries; e; e = e->next) {
    if (!strcmp(e->name, name)) {
      return e;
    }
  }
  return NULL;
}
static entry_t *get(ns_t *n, const char *name) {
  entry_t *e = find(n, name);
  if (e) {
    return e;
  }
  e = calloc(1, sizeof *e);
  e->name = strdup(name);
  e->next = n->entries;
  n->entries = e;
  return e;
}
static ns_t *ns_for_port(mach_port_t port) {   // caller holds gLock
  for (ns_t *n = gApps; n; n = n->next) {
    if (n->port == port) {
      return n;
    }
  }
  for (ns_t *n = gContainers; n; n = n->next) {
    if (n->port == port) {
      return n;
    }
  }
  return &gGlobal;
}
static ns_t *ns_for_pid(pid_t pid) {   // caller holds gLock
  for (ns_t *n = gApps; n; n = n->next) {
    for (int i = 0; i < 64 && n->pids[i]; i++) {
      if (n->pids[i] == pid) {
        return n;
      }
    }
  }
  return NULL;
}
static void ns_note(ns_t *n, pid_t pid) {   // caller holds gLock
  for (int i = 0; i < 64; i++) {
    if (n->pids[i] == pid) {
      return;
    }
    if (!n->pids[i]) {
      n->pids[i] = pid;
      return;
    }
  }
}
// Register a send right (consumes one user ref of `send`).
static void reg(ns_t *n, const char *name, mach_port_t send, uint32_t flags) {
  pthread_mutex_lock(&gLock);
  entry_t *e = get(n, name);
  if (e->send) {
    mach_port_deallocate(mach_task_self(), e->send);
  }
  e->send = send;
  e->flags = flags;
  pthread_mutex_unlock(&gLock);
}
static int port_alive(mach_port_t p) {
  mach_port_type_t t = 0;
  return p && mach_port_type(mach_task_self(), p, &t) == KERN_SUCCESS && !(t & MACH_PORT_TYPE_DEAD_NAME) && (t & (MACH_PORT_TYPE_SEND | MACH_PORT_TYPE_RECEIVE));
}
// Makes the port of a service whose process hasn't checked in yet: lookups find it and messages wait in it.
static void declare(ns_t *n, const char *name) {   // caller holds gLock
  entry_t *e = get(n, name);
  if (e->recv || port_alive(e->send)) {
    return;
  }
  if (e->send) {
    mach_port_deallocate(mach_task_self(), e->send);
  }
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &e->recv);
  mach_port_insert_right(mach_task_self(), e->recv, e->recv, MACH_MSG_TYPE_MAKE_SEND);
  e->send = e->recv;
}
typedef struct daemon daemon_t;
static daemon_t *daemon_in(ns_t *n, const char *name);
// Hand out a receive right for `name` (check-in); creates the port on demand, keeps a send right for lookups.
// A daemon's service ports come back when it dies (as with launchd): the receive right with any queued messages
// returns to us instead of being destroyed, so clients' send rights stay valid and the daemon is relaunched when the
// next message arrives (idle_watch) — a crashed or restarted cfprefsd doesn't cut off the apps that were using it.
static mach_port_t checkin(ns_t *n, const char *name) {
  pthread_mutex_lock(&gLock);
  entry_t *e = get(n, name);
  mach_port_t r = e->recv;
  if (!r) {
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &r);
    mach_port_insert_right(mach_task_self(), r, r, MACH_MSG_TYPE_MAKE_SEND);
    if (e->send) {
      mach_port_deallocate(mach_task_self(), e->send);
    }
    e->send = r;  // the send right is a separate user ref under the same name; receive right leaves with the reply
  }
  e->recv = MACH_PORT_NULL;
  pthread_mutex_unlock(&gLock);
  if (daemon_in(n, name)) {
    mach_port_move_member(mach_task_self(), r, MACH_PORT_NULL);   // out of gIdle, if it was waiting there
    mach_port_t prev = MACH_PORT_NULL;
    mach_port_request_notification(mach_task_self(), r, MACH_NOTIFY_PORT_DESTROYED, 0, gReturned, MACH_MSG_TYPE_MAKE_SEND_ONCE, &prev);
    if (prev) {
      mach_port_deallocate(mach_task_self(), prev);
    }
  }
  return r;
}
static mach_port_t lookup_in(ns_t *n, const char *name, uint32_t *flags) {
  entry_t *e = find(n, name);
  if (e && e->send) {
    mach_port_type_t t = 0;
    if (mach_port_type(mach_task_self(), e->send, &t) == KERN_SUCCESS && (t & (MACH_PORT_TYPE_SEND | MACH_PORT_TYPE_RECEIVE)) && !(t & MACH_PORT_TYPE_DEAD_NAME)) {
      e->lookups++;
      if (flags) {
        *flags = e->flags;
      }
      return e->send;
    }
  }
  return MACH_PORT_NULL;
}
static mach_port_t lookup(ns_t *n, const char *name, uint32_t *flags) {
  mach_port_t p = MACH_PORT_NULL;
  pthread_mutex_lock(&gLock);
  for (; n && !p; n = n->outer) {
    p = lookup_in(n, name, flags);
  }
  pthread_mutex_unlock(&gLock);
  return p;
}
// A per-PID service (BOOTSTRAP_PER_PID_SERVICE), which many processes check in under one name, e.g. every app's
// accessibility server: found by name and process ID in whichever namespace it is, so apps reach each other's.
static void per_pid_name(char *out, size_t size, const char *name, pid_t pid) {
  snprintf(out, size, "%s#%d", name, pid);
}
static mach_port_t lookup_per_pid(const char *name) {
  pthread_mutex_lock(&gLock);
  mach_port_t p = lookup_in(&gGlobal, name, NULL);
  for (ns_t *n = gApps; n && !p; n = n->next) {
    p = lookup_in(n, name, NULL);
  }
  pthread_mutex_unlock(&gLock);
  return p;
}
static void free_entries(entry_t *e) {
  while (e) {
    entry_t *nx = e->next;
    if (e->send) {
      mach_port_deallocate(mach_task_self(), e->send);
    }
    if (e->recv) {
      mach_port_mod_refs(mach_task_self(), e->recv, MACH_PORT_RIGHT_RECEIVE, -1);
    }
    free(e->name);
    free(e);
    e = nx;
  }
}
static const char *pname(pid_t pid) {
  static char b[64];
  b[0] = 0;
  proc_name(pid, b, sizeof b);
  return b;
}


// ------------------------------------------------------------------ on-demand sim daemons (what launchd_sim does)
// The runtime's LaunchDaemons/LaunchAgents plists map MachServices -> program. For allow-listed labels, the first
// lookup of one of those names pre-creates the port (callers get a send right at once; messages queue), and spawns
// the daemon with our namespace as its bootstrap; its check-in then receives the queued receive right.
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
static char **gChildEnv;   // base environment for children (set in main)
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

static int allowed(const char *label) {
  const char *list = getenv("SIMNS_DAEMONS");
  if (!list) {
    list = "com.apple.notifyd,com.apple.trustd,com.apple.securityd,com.apple.cfprefsd.xpc.daemon,com.apple.cfprefsd.xpc.agent,"
                    "com.apple.containermanagerd,com.apple.nsurlsessiond,com.apple.geod,com.apple.audio.systemsoundserver-simd,"
                    "com.apple.ids_simd,com.apple.nanoregistryd,com.apple.wcd,com.apple.FileCoordination,com.apple.locationd,"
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
static void load_daemons(void) {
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
static ns_t *ensure_daemon(ns_t *n, const char *name) {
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
static void stop_daemons(void) {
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
static void *stop_idle_daemons(void *arg) {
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

static void on_term(int sig) {
  stop_daemons();
  _exit(128 + sig);
}

// ------------------------------------------------------------------ jobs that runningboardd submits (OSLaunchdJob)
typedef struct job {
  uuid_t handle, instance;
  xpc_object_t spec;      // the job's plist, or the XPCService dictionary of an extension
  char *path, *label;
  uint64_t type;          // service-type: 4 an app, 6 an extension
  pid_t host, pid, app;
  ns_t *ns;
  audit_token_t creator;
  entry_t *services;
  int state, status;      // job-state: 0 never ran, 1 runs, 2 failed to spawn, 3 exited
  int watched;            // by a thread, which frees it if its namespace is gone
  mach_port_t monitor;
  xpc_object_t rearm;     // holds the monitor's send-once right, whose release would read as the end of launchd
  struct job *next;
} job_t;
static job_t *gJobs;

static job_t *job_with_handle(xpc_object_t msg) {
  const uint8_t *handle = xpc_dictionary_get_uuid(msg, "job-handle");
  for (job_t *j = handle ? gJobs : NULL; j; j = j->next) {
    if (!uuid_compare(j->handle, handle)) {
      return j;
    }
  }
  return NULL;
}
// Each app has a RunningBoard, which knows the processes of the Mac and must take only its own for jobs.
static job_t *job_with_pid(ns_t *asker, pid_t pid) {
  for (job_t *j = pid > 0 ? gJobs : NULL; j; j = j->next) {
    if (j->pid == pid && j->state == 1 && (asker == &gGlobal || j->ns == asker)) {
      return j;
    }
  }
  return NULL;
}
static void job_service(job_t *j, const char *name) {
  for (entry_t *e = j->services; e; e = e->next) {
    if (!strcmp(e->name, name)) {
      return;
    }
  }
  entry_t *e = calloc(1, sizeof *e);
  e->name = strdup(name);
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &e->recv);
  mach_port_insert_right(mach_task_self(), e->recv, e->recv, MACH_MSG_TYPE_MAKE_SEND);
  e->send = e->recv;
  e->next = j->services;
  j->services = e;
}
static job_t *job_new(ns_t *ns, uint64_t type, const char *label, const char *path, xpc_object_t spec) {
  job_t *j = calloc(1, sizeof *j);
  uuid_generate(j->handle);
  j->ns = ns;
  j->type = type;
  j->label = strdup(label);
  j->path = strdup(path);
  j->spec = xpc_retain(spec);
  if (type != 1) {
    job_service(j, label);
  }
  xpc_object_t subs = xpc_dictionary_get_dictionary(spec, "_AdditionalSubServices");
  if (subs) {
    xpc_dictionary_apply(subs, ^bool(const char *key, xpc_object_t value) {
      char name[512];
      snprintf(name, sizeof name, "%s.%s", label, key);
      job_service(j, name);
      return true;
    });
  }
  xpc_object_t services = xpc_dictionary_get_dictionary(spec, "MachServices");
  if (services) {
    xpc_dictionary_apply(services, ^bool(const char *key, xpc_object_t value) {
      job_service(j, key);
      return true;
    });
  }
  j->next = gJobs;
  gJobs = j;
  return j;
}
static void job_free(job_t *j) {   // caller holds gLock
  job_t **p = &gJobs;
  while (*p != j) {
    p = &(*p)->next;
  }
  *p = j->next;
  free_entries(j->services);
  xpc_release(j->spec);
  if (j->rearm) {
    xpc_release(j->rearm);
  }
  free(j->path);
  free(j->label);
  free(j);
}
static void jobs_leave(ns_t *n) {   // caller holds gLock
  for (job_t *j = gJobs, *next; j; j = next) {
    next = j->next;
    if (j->ns == n && j->watched) {
      j->ns = NULL;
    } else if (j->ns == n) {
      job_free(j);
    }
  }
}
static void job_info(job_t *j, xpc_object_t d) {
  xpc_dictionary_set_uint64(d, "job-state", j->state);
  xpc_dictionary_set_int64(d, "pid", j->state == 1 ? j->pid : 0);
  xpc_dictionary_set_int64(d, "spawn-error", j->state == 2 ? j->status : 0);
  xpc_dictionary_set_string(d, "program", j->path);
  if (!uuid_is_null(j->instance)) {
    xpc_dictionary_set_uuid(d, "instance", j->instance);
  }
  if (j->state == 3) {
    xpc_dictionary_set_int64(d, "wait4-status", j->status);
    xpc_dictionary_set_uint64(d, "os-reason-ns", 0);
    xpc_dictionary_set_uint64(d, "os-reason-code", 0);
    xpc_dictionary_set_uint64(d, "os-reason-flags", 0);
  }
}
static void job_attributes(job_t *j, xpc_object_t reply) {
  xpc_object_t a = xpc_dictionary_create(NULL, NULL, 0), endpoints = xpc_array_create(NULL, 0);
  xpc_dictionary_set_string(a, "label", j->label);
  xpc_dictionary_set_string(a, "program", j->path);
  xpc_dictionary_set_string(a, "path", j->path);
  xpc_dictionary_set_uint64(a, "service-type", j->type);
  xpc_dictionary_set_int64(a, "XPCExtensionHostPID", j->host);
  xpc_dictionary_set_bool(a, "XPCExtensionXPCBundle", j->type == 6);
  if (!uuid_is_null(j->instance)) {
    xpc_dictionary_set_uuid(a, "instance", j->instance);
  }
  xpc_object_t extra = xpc_dictionary_get_value(j->spec, "_AdditionalProperties");
  if (extra) {
    xpc_dictionary_set_value(a, "additional-properties", extra);
  }
  for (entry_t *e = j->services; e; e = e->next) {
    xpc_object_t d = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(d, "XPCServiceEndpointName", e->name);
    xpc_dictionary_set_bool(d, "XPCServiceEndpointNonLaunching", false);
    xpc_dictionary_set_mach_send(d, "XPCServiceEndpointPort", e->send);
    xpc_array_append_value(endpoints, d);
    xpc_release(d);
  }
  xpc_dictionary_set_value(a, "XPCServiceEndpoints", endpoints);
  xpc_release(endpoints);
  xpc_dictionary_set_value(reply, "attrs", a);
  xpc_release(a);
}
static void *job_watch(void *arg) {
  job_t *j = arg;
  int kq = kqueue();
  struct kevent ev[2];
  EV_SET(&ev[0], j->pid, EVFILT_PROC, EV_ADD, NOTE_EXIT, 0, NULL);
  EV_SET(&ev[1], j->app, EVFILT_PROC, EV_ADD, NOTE_EXIT, 0, NULL);
  if (kevent(kq, ev, 2, ev, 1, NULL) > 0 && (pid_t)ev[0].ident != j->pid) {
    kill(j->pid, SIGKILL);
  }
  close(kq);
  int status = 0;
  waitpid(j->pid, &status, 0);
  pthread_mutex_lock(&gLock);
  j->state = 3;
  j->status = status;
  xpc_object_t d = xpc_dictionary_create(NULL, NULL, 0);
  job_info(j, d);
  mach_port_t monitor = j->monitor;
  pthread_mutex_unlock(&gLock);
  L("job %s (pid %d) ended, status 0x%x", j->label, j->pid, status);
  if (monitor) {
    xpc_pipe_t pipe = xpc_pipe_create_from_port(monitor, 0);
    if (pipe) {   // or who asked has ended too
      xpc_pipe_simpleroutine(pipe, d);
      xpc_release(pipe);
    }
  }
  xpc_release(d);
  pthread_mutex_lock(&gLock);
  if (!--j->watched && !j->ns) {
    job_free(j);
  }
  pthread_mutex_unlock(&gLock);
  return NULL;
}
static void job_run(job_t *j) {
  j->state = 1;
  j->watched++;
  pthread_t t;
  pthread_create(&t, NULL, job_watch, j);
  pthread_detach(t);
}
static void job_start(job_t *j) {
  xpc_object_t args = xpc_dictionary_get_array(j->spec, "ProgramArguments");
  size_t argc = args ? xpc_array_get_count(args) : 0;
  char **argv = calloc(argc + 2, sizeof *argv);
  argv[0] = j->path;
  for (size_t i = 1; i < argc; i++) {
    argv[i] = (char *)xpc_array_get_string(args, i);
  }
  xpc_object_t set = xpc_dictionary_get_dictionary(j->spec, "EnvironmentVariables");
  const char *container = xpc_dictionary_get_string(j->spec, "_SandboxContainer");
  int base = 0;
  while (gChildEnv[base]) {
    base++;
  }
  char **env = calloc(base + (set ? xpc_dictionary_get_count(set) : 0) + 5, sizeof *env);
  __block int k = 0;
  if (set) {
    xpc_dictionary_apply(set, ^bool(const char *key, xpc_object_t value) {
      const char *string = xpc_string_get_string_ptr(value);
      return !string || asprintf(&env[k++], "%s=%s", key, string) > 0;
    });
  }
  asprintf(&env[k++], "XPC_SERVICE_NAME=%s", j->label);
  if (container) {
    asprintf(&env[k++], "HOME=%s", container);
    asprintf(&env[k++], "CFFIXED_USER_HOME=%s", container);
    asprintf(&env[k++], "TMPDIR=%s/tmp", container);
  }
  int own = k;
  for (char **e = gChildEnv; *e; e++) {
    size_t name = strcspn(*e, "=") + 1;
    int i = 0;
    while (i < own && strncmp(env[i], *e, name)) {
      i++;
    }
    if (i == own) {
      env[k++] = *e;
    }
  }
  posix_spawnattr_t attr;
  posix_spawnattr_init(&attr);
  mach_port_insert_right(mach_task_self(), j->ns->port, j->ns->port, MACH_MSG_TYPE_MAKE_SEND);
  posix_spawnattr_setspecialport_np(&attr, j->ns->port, TASK_BOOTSTRAP_PORT);
  posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  for (int i = 0; i < 3; i++) {
    posix_spawn_file_actions_addinherit_np(&fa, i);
  }
  int r = SpawnLoadingFast(&j->pid, getenv("SIMNS_SIMBOX"), &fa, &attr, argv, env);
  mach_port_deallocate(mach_task_self(), j->ns->port);
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&attr);
  j->state = 2;
  j->status = r;
  L("job %s: pid %d (%s)", j->label, j->pid, r ? strerror(r) : "runs");
  if (!r) {
    job_run(j);
  }
}
static void job_monitor(job_t *j, xpc_object_t reply) {
  mach_port_t r;
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &r);
  mach_port_insert_right(mach_task_self(), r, r, MACH_MSG_TYPE_MAKE_SEND);
  j->monitor = r;
  xpc_dictionary_set_mach_recv(reply, "monitor", r);
}
// SpringBoard and its daemons, which the app started: RunningBoard lets them do what it lets a daemon of their name.
static job_t *job_adopt(ns_t *asker, pid_t pid) {
  job_t *known = job_with_pid(asker, pid);
  if (known) {
    return known;
  }
  ns_t *n = ns_for_pid(pid);
  char name[64] = "", path[4096] = "", label[96];
  proc_name(pid, name, sizeof name);
  proc_pidpath(pid, path, sizeof path);
  if (!n || (asker != &gGlobal && n != asker) || !listed(kShell, name)) {
    return NULL;
  }
  snprintf(label, sizeof label, "com.apple.%s", name);
  xpc_object_t spec = xpc_dictionary_create(NULL, NULL, 0);
  job_t *j = job_new(n, 1, label, path, spec);
  xpc_release(spec);
  j->pid = pid;
  j->app = n->pids[0];
  job_run(j);
  return j;
}
// chronod wants the widgets of every app there is.
static int in_app(ns_t *n, const char *path) {
  char app[4096] = "", real[PATH_MAX] = "";
  proc_pidpath(n->pids[0], app, sizeof app);
  char *name = strrchr(app, '/');
  return name && realpath(path, real) && !strncmp(real, app, name + 1 - app);
}
// Answers a launchd job routine, or returns an errno.
static int handle_job(uint32_t routine, xpc_object_t msg, xpc_object_t reply, ns_t *ns, audit_token_t asker) {   // caller holds gLock
  pid_t pid = audit_token_to_pid(asker);
  job_t *j = job_with_handle(msg);
  switch (routine) {
    case 711: {
      j = job_with_pid(ns, pid);
      if (!j) {
        return 113;
      }
      xpc_object_t none = xpc_dictionary_create(NULL, NULL, 0);
      xpc_dictionary_set_value(reply, "bootstrap", none);
      xpc_release(none);
      xpc_dictionary_set_data(reply, "creator", &j->creator, sizeof j->creator);
      return 0;
    }
    case 712: {
      j = job_adopt(ns, (pid_t)xpc_dictionary_get_int64(msg, "pid"));
      if (!j) {
        return 113;
      }
      job_attributes(j, reply);
      return 0;
    }
    case 716:
      return 0;
    case 718: {
      j = job_with_pid(ns, pid);
      if (!j) {
        return 113;
      }
      xpc_dictionary_set_string(reply, "identifier", j->label);
      xpc_dictionary_set_value(reply, "xpcservice-dict", j->spec);
      return 0;
    }
    case 720:
      j = job_with_pid(ns, (pid_t)xpc_dictionary_get_int64(msg, "pid"));
      if (!j) {
        return 113;
      }
      if (!uuid_is_null(j->instance)) {
        xpc_dictionary_set_uuid(reply, "instance", j->instance);
      }
      return 0;
    case 1004: {
      xpc_object_t none = xpc_array_create(NULL, 0);
      xpc_dictionary_set_value(reply, "handles", none);
      xpc_release(none);
      return 0;
    }
    case 1000:
    case 1011: {
      xpc_object_t plist = xpc_dictionary_get_dictionary(msg, "plist");
      const char *label = plist ? xpc_dictionary_get_string(plist, "Label") : NULL;
      xpc_object_t args = plist ? xpc_dictionary_get_array(plist, "ProgramArguments") : NULL;
      const char *path = plist ? xpc_dictionary_get_string(plist, "Program") : NULL;
      if (!path && args) {
        path = xpc_array_get_string(args, 0);
      }
      if (!label || !path || ns == &gGlobal) {
        return 2;
      }
      j = job_new(ns, 4, label, path, plist);
      j->creator = asker;
      j->app = ns->pids[0];
      if (routine == 1000) {
        job_start(j);
      }
      xpc_dictionary_set_uuid(reply, "job-handle", j->handle);
      job_info(j, reply);
      if (xpc_dictionary_get_bool(msg, "monitor")) {
        job_monitor(j, reply);
      }
      return 0;
    }
    case 1007: {
      const char *path = xpc_dictionary_get_string(msg, "path");
      xpc_object_t overlay = xpc_dictionary_get_dictionary(msg, "overlay");
      xpc_object_t service = overlay ? xpc_dictionary_get_dictionary(overlay, "XPCService") : NULL;
      xpc_object_t names = service ? xpc_dictionary_get_array(service, "_ManagedBy_Services") : NULL;
      const char *label = names ? xpc_array_get_string(names, 0) : NULL;
      pid_t host = (pid_t)xpc_dictionary_get_uint64(msg, "handle");
      ns_t *n = ns_for_pid(host);
      if (!path || !label || !n || !in_app(n, path)) {
        return 2;
      }
      j = job_new(n, 6, label, path, service);
      j->host = host;
      j->creator = asker;
      j->app = n->pids[0];
      xpc_dictionary_set_uuid(reply, "job-handle", j->handle);
      job_info(j, reply);
      return 0;
    }
    case 1008:
      j = job_adopt(ns, (pid_t)xpc_dictionary_get_int64(msg, "pid"));
      if (!j) {
        return 113;
      }
      xpc_dictionary_set_uuid(reply, "job-handle", j->handle);
      return 0;
    case 1012: {
      mach_port_t p = xpc_dictionary_copy_mach_send(msg, "endpoint");
      mach_port_deallocate(mach_task_self(), p);
      for (j = gJobs; j; j = j->next) {
        for (entry_t *e = j->services; e; e = e->next) {
          if (e->send == p) {
            xpc_dictionary_set_uuid(reply, "job-handle", j->handle);
            return 0;
          }
        }
      }
      return 113;
    }
  }
  if (routine < 1000) {
    return ENOTSUP;
  }
  if (!j) {
    return 113;
  }
  switch (routine) {
    case 1001:
      job_info(j, reply);
      job_monitor(j, reply);
      return 0;
    case 1002:
      if (j->rearm) {
        xpc_release(j->rearm);
      }
      j->rearm = xpc_retain(msg);
      return 0;
    case 1003:
      if (j->state == 1) {
        kill(j->pid, SIGKILL);
      }
      return 0;
    case 1006:
      if (j->state != 1) {
        job_start(j);
      }
      job_info(j, reply);
      return 0;
    case 1009:
      job_attributes(j, reply);
      return 0;
    case 1010: {
      const uint8_t *instance = xpc_dictionary_get_uuid(msg, "instance-uuid");
      if (!instance) {
        return EINVAL;
      }
      job_t *i = gJobs;
      while (i && (i->state != 1 || strcmp(i->label, j->label) || uuid_compare(i->instance, instance))) {
        i = i->next;
      }
      if (!i) {
        i = job_new(j->ns, j->type, j->label, j->path, j->spec);
        i->host = j->host;
        i->creator = j->creator;
        i->app = j->app;
        uuid_copy(i->instance, instance);
      }
      xpc_dictionary_set_uuid(reply, "job-handle", i->handle);
      return 0;
    }
    case 1013:
      xpc_dictionary_set_uuid(reply, "job-handle", j->handle);
      return 0;
    case 1015:
      job_info(j, reply);
      return 0;
  }
  return ENOTSUP;
}
// The port of a job's service: for the job itself, or for who names its instance.
static entry_t *job_entry(pid_t pid, const uint8_t *instance, const char *name) {   // caller holds gLock
  for (job_t *j = gJobs; j; j = j->next) {
    if (instance ? uuid_compare(j->instance, instance) == 0 : (j->pid == pid && j->state == 1)) {
      for (entry_t *e = j->services; e; e = e->next) {
        if (!strcmp(e->name, name)) {
          return e;
        }
      }
    }
  }
  return NULL;
}

static void handle_pipe(mach_msg_header_t *h, audit_token_t asker) {
  pid_t pid = audit_token_to_pid(asker);
  uint32_t routine = h->msgh_id & 0xffffff;
  int wants_reply = (h->msgh_id & 0x40000000) != 0;
  // routine 406 (xpc_event_publisher arm poll) is one-way with a send-once reply port that launchd holds while the
  // publisher lives; detaching it before libxpc decodes the message keeps xpc_release from sending MACH_NOTIFY_SEND_ONCE
  if (routine == 406 && MACH_MSGH_BITS_REMOTE(h->msgh_bits) == MACH_MSG_TYPE_PORT_SEND_ONCE) {
    static mach_port_t polls[16];
    mach_port_t so = h->msgh_remote_port;
    h->msgh_remote_port = MACH_PORT_NULL;
    h->msgh_bits = MACH_MSGH_BITS_SET(0, MACH_MSGH_BITS_LOCAL(h->msgh_bits), MACH_MSGH_BITS_VOUCHER(h->msgh_bits), MACH_MSGH_BITS_OTHER(h->msgh_bits));
    for (int i = 0; i < 16; i++) {
      mach_port_type_t t = 0;
      if (polls[i] && (mach_port_type(mach_task_self(), polls[i], &t) != KERN_SUCCESS || (t & MACH_PORT_TYPE_DEAD_NAME))) {
        mach_port_deallocate(mach_task_self(), polls[i]);
        polls[i] = MACH_PORT_NULL;
      }
      if (!polls[i] && so) {
        polls[i] = so;
        so = MACH_PORT_NULL;
      }
    }
  }
  // libxpc's decoder only accepts bare type ids (and reads the audit trailer that follows the body)
  h->msgh_id &= 0xff000000u;
  mach_msg_header_t *copy = NULL;
  void *dm = dispatch_mach_msg_create(h, round_msg(h->msgh_size) + sizeof(mach_msg_audit_trailer_t), NULL /*DEFAULT: copy*/, &copy);
  xpc_object_t msg = NULL;
  if (xpc_receive_mach_msg(dm, 0, 0, 0, &msg) != 0 || !msg) {
    L("pid %d: undecodable pipe msg id=%x", pid, h->msgh_id);
    dispatch_release(dm);
    return;
  }
  const char *name = xpc_dictionary_get_string(msg, "name");
  if (!name) {
    name = "";
  }
  pthread_mutex_lock(&gLock);
  ns_t *n = ns_for_port(h->msgh_local_port);
  if (n != &gGlobal) {
    ns_note(n, pid);
  }
  pthread_mutex_unlock(&gLock);
  xpc_object_t reply = wants_reply ? xpc_dictionary_create_reply(msg) : NULL;
  const char *who = pname(pid);
  char per_pid[192] = "";
  if (xpc_dictionary_get_uint64(msg, "flags") & 1) {
    int64_t target = xpc_dictionary_get_int64(msg, "targetpid");
    per_pid_name(per_pid, sizeof per_pid, name, target ? (pid_t)target : pid);
    name = per_pid;
  }
  switch (routine) {
    case 207:
      case 804: {
        daemon_t *d = daemon_in(&gGlobal, name);
        pthread_mutex_lock(&gLock);
        static int shell;   // SpringBoard has run here
        int hidden = 0;
        if (d && listed(kShellDaemons, d->label)) {
          int asks = listed(kShell, who) || job_with_pid(n, pid);
          shell |= asks;
          hidden = !asks && (n != &gGlobal || !shell);
        }
        // for locationd geod would load 50 MB of maps into each data directory; it gives locations without them
        hidden |= d && !strcmp(d->label, "com.apple.geod") && !strcmp(who, "locationd");
        int here = n != &gGlobal && lookup_in(n, name, NULL);
        pthread_mutex_unlock(&gLock);
        ns_t *at = hidden || here ? n : ensure_daemon(n, name);
        uint32_t fl = 0;
        const uint8_t *instance = xpc_dictionary_get_uuid(msg, "instance");
        pthread_mutex_lock(&gLock);
        entry_t *own = instance ? job_entry(0, instance, name) : NULL;
        pthread_mutex_unlock(&gLock);
        mach_port_t p = own ? own->send : hidden ? MACH_PORT_NULL : per_pid[0] ? lookup_per_pid(name) : lookup(at, name, &fl);
        static char seen[64][128];
        static unsigned nseen;   // log each missing name once
        int dup = 0;
        if (!p) {
          for (unsigned i = 0; i < nseen; i++) {
            if (!strcmp(seen[i], name)) {
              dup = 1;
            }
          }
          if (!dup && nseen < 64) {
            strlcpy(seen[nseen++], name, 128);
          }
        }
        if (!dup) {
          L("%-16s %d  %s %-60s -> %s%s", who, pid, routine == 207 ? "lookup  " : "endpoint", name, p ? "OK" : "MISSING", (fl & SIMNS_F_HOST_SIDE) ? " (host)" : "");
        }
        if (reply) {
          if (p) {
            xpc_dictionary_set_mach_send(reply, "port", p);
            if (routine == 804) {
              xpc_dictionary_set_bool(reply, "non-launching", false);
            }
          }
          else {
            xpc_dictionary_set_int64(reply, "error", routine == 207 ? 1102 : 3);
          }
        }
        break;
      }
    case 204: {
      mach_port_t p = xpc_dictionary_copy_mach_send(msg, "port");
      L("%-16s %d  register %s port=%x", who, pid, name, p);
      if (p) {
        reg(n, name, p, 0);
      }
      if (reply) {
        xpc_dictionary_set_int64(reply, "error", 0);
      }
      break;
    }
    case 206:
      case 805: {
        pthread_mutex_lock(&gLock);
        entry_t *own = job_entry(pid, NULL, name);
        mach_port_t r = own ? own->recv : MACH_PORT_NULL;
        if (own) {
          own->recv = MACH_PORT_NULL;
        }
        pthread_mutex_unlock(&gLock);
        if (!r) {
          r = checkin(n, name);
        }
        L("%-16s %d  checkin  %s (%s)", who, pid, name, routine == 805 ? "xpc listener" : "bootstrap");
        if (reply) {
          xpc_dictionary_set_mach_recv(reply, "port", r);
        }
        break;
      }
    case 403:   // xpc_event_publisher_activate (notifyd): fetch subscriptions {stream} -> {events:[], initial-load-completed:true}
      if (reply) {
        xpc_object_t ev = xpc_array_create(NULL, 0);
        xpc_dictionary_set_value(reply, "events", ev);
        xpc_release(ev);
        xpc_dictionary_set_bool(reply, "initial-load-completed", true);
        xpc_dictionary_set_int64(reply, "error", 0);
      }
      break;
    case 406:   // xpc_event_publisher_activate: arm poll (send-once reply port held above)
      break;
    case 711:
    case 712:
    case 716:
    case 718:
    case 720:
    case 1000 ... 1016: {
      xpc_object_t answer = reply ? xpc_retain(reply) : xpc_dictionary_create(NULL, NULL, 0);
      pthread_mutex_lock(&gLock);
      int error = handle_job(routine, msg, answer, n, asker);
      pthread_mutex_unlock(&gLock);
      if (routine != 712) {
        L("%-16s %d  job routine %u -> %d", who, pid, routine, error);
      }
      xpc_dictionary_set_int64(answer, "error", error);
      xpc_release(answer);
      break;
    }
    default: {
      char *d = xpc_copy_description(msg);
      L("%-16s %d  routine %u (unhandled) %s", who, pid, routine, d ? d : "");
      free(d);
      if (reply) {
        xpc_dictionary_set_int64(reply, "error", 45 /*ENOTSUP*/);
      }
    }
  }
  if (reply) {
    int r = xpc_pipe_routine_reply(reply);
    if (r) {
      L("reply failed %d", r);
    }
    xpc_release(reply);
  }
  xpc_release(msg);
  dispatch_release(dm);
}

// The namespace of a data container, for one more app's.
static ns_t *join_container(const char *home) {
  ns_t *c = gContainers;
  while (c && strcmp(c->home, home)) {
    c = c->next;
  }
  if (!c) {
    c = calloc(1, sizeof *c);
    c->home = strdup(home);
    c->outer = &gGlobal;
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &c->port);
    mach_port_insert_right(mach_task_self(), c->port, c->port, MACH_MSG_TYPE_MAKE_SEND);
    mach_port_move_member(mach_task_self(), c->port, gSet);
    pthread_mutex_lock(&gLock);
    c->next = gContainers;
    gContainers = c;
    pthread_mutex_unlock(&gLock);
  }
  c->apps++;
  return c;
}
// Its daemons end with the last of its apps.
static void leave_container(ns_t *c) {
  if (--c->apps) {
    return;
  }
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
  pthread_mutex_lock(&gLock);
  ns_t **p = &gContainers;
  while (*p != c) {
    p = &(*p)->next;
  }
  *p = c->next;
  free_entries(c->entries);
  pthread_mutex_unlock(&gLock);
  pthread_mutex_unlock(&gDaemonLock);
  mach_port_mod_refs(mach_task_self(), c->port, MACH_PORT_RIGHT_RECEIVE, -1);
  mach_port_deallocate(mach_task_self(), c->port);
  free(c->home);
  free(c);
}

static void handle_ctl(mach_msg_header_t *h) {
  switch (h->msgh_id) {
    case SIMNS_MSG_REGISTER: {
      simns_register_msg_t *m = (simns_register_msg_t *)h;
      m->name[SIMNS_NAME_MAX - 1] = 0;
      L("ctl register %s port=%x%s", m->name, m->port.name, (m->flags & SIMNS_F_HOST_SIDE) ? " (host)" : "");
      reg(&gGlobal, m->name, m->port.name, m->flags);
      break;
    }
    case SIMNS_MSG_LOOKUP: {
      simns_register_msg_t *m = (simns_register_msg_t *)h;
      m->name[SIMNS_NAME_MAX - 1] = 0;
      ensure_daemon(&gGlobal, m->name);
      mach_port_t p = lookup(&gGlobal, m->name, NULL);
      simns_port_msg_t r = {0};
      r.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0) | (p ? MACH_MSGH_BITS_COMPLEX : 0);
      r.h.msgh_size = sizeof r;
      r.h.msgh_remote_port = h->msgh_remote_port;
      r.h.msgh_id = SIMNS_MSG_LOOKUP_REPLY;
      r.b.msgh_descriptor_count = p ? 1 : 0;
      r.port.name = p;
      r.port.disposition = MACH_MSG_TYPE_COPY_SEND;
      r.port.type = MACH_MSG_PORT_DESCRIPTOR;
      kern_return_t kr = mach_msg(&r.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof r, 0, 0, 1000, 0);
      L("ctl lookup %s -> %s (reply kr=%x)", m->name, p ? "OK" : "MISSING", kr);
      break;
    }
    case SIMNS_MSG_READY:
      L("host helper ready");
      gReady = 1;
      break;
    case SIMNS_MSG_DUMP:
      pthread_mutex_lock(&gLock);
      for (ns_t *n = &gGlobal; n; n = (n == &gGlobal) ? gApps : n->next) {
        L("namespace %x%s", n->port, n == &gGlobal ? " (global)" : "");
        for (entry_t *e = n->entries; e; e = e->next) {
          L("  %-60s send=%x recv=%x lookups=%u", e->name, e->send, e->recv, e->lookups);
        }
      }
      pthread_mutex_unlock(&gLock);
      break;
    case SIMNS_MSG_NEW_NS: {
      mach_port_t me = mach_task_self(), p;
      mach_port_allocate(me, MACH_PORT_RIGHT_RECEIVE, &p);
      mach_port_move_member(me, p, gSet);
      simns_path_msg_t *m = (simns_path_msg_t *)h;
      m->path[SIMNS_PATH_MAX - 1] = 0;
      ns_t *n = calloc(1, sizeof *n);
      n->port = p;
      n->outer = m->path[0] ? join_container(m->path) : &gGlobal;
      pthread_mutex_lock(&gLock);
      n->next = gApps;
      gApps = n;
      pthread_mutex_unlock(&gLock);
      simns_port_msg_t r = {0};
      r.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0) | MACH_MSGH_BITS_COMPLEX;
      r.h.msgh_size = sizeof r;
      r.h.msgh_remote_port = h->msgh_remote_port;
      r.h.msgh_id = SIMNS_MSG_NS_REPLY;
      r.b.msgh_descriptor_count = 1;
      r.port.name = p;
      r.port.disposition = MACH_MSG_TYPE_MAKE_SEND;
      r.port.type = MACH_MSG_PORT_DESCRIPTOR;
      kern_return_t kr = mach_msg(&r.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof r, 0, 0, 1000, 0);
      // tear the namespace down once nobody (host, app) holds a send right any more
      mach_port_t prev = MACH_PORT_NULL;
      mach_port_request_notification(me, p, MACH_NOTIFY_NO_SENDERS, 1, p, MACH_MSG_TYPE_MAKE_SEND_ONCE, &prev);
      L("new namespace %x (reply kr=%x)", p, kr);
      break;
    }
    default:
      L("ctl: unknown msg %x", h->msgh_id);
      mach_msg_destroy(h);
  }
}

static void destroy_ns(mach_port_t port) {
  pthread_mutex_lock(&gLock);
  ns_t **pp = &gApps, *n = NULL;
  while (*pp) {
    if ((*pp)->port == port) {
      n = *pp;
      *pp = n->next;
      jobs_leave(n);
      break;
    } pp = &(*pp)->next;
  }
  pthread_mutex_unlock(&gLock);
  if (!n) {
    return;
  }
  if (n->outer != &gGlobal) {
    leave_container(n->outer);
  }
  free_entries(n->entries);
  mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
  L("namespace %x destroyed", port);
  free(n);
  pthread_mutex_lock(&gLock);
  int last = gApps == NULL;
  pthread_mutex_unlock(&gLock);
  if (last) {
    pthread_t t;
    if (pthread_create(&t, NULL, stop_idle_daemons, NULL) == 0) {
      pthread_detach(t);
    }
  }
}

static void *serve(void *arg) {
  size_t cap = 64 * 1024;
  mach_msg_header_t *h = malloc(cap);
  for (;;) {
    kern_return_t kr = mach_msg(h, MACH_RCV_MSG | MACH_RCV_LARGE | MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) | MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT),
                                0, (mach_msg_size_t)cap, gSet, 0, 0);
    if (kr == MACH_RCV_TOO_LARGE) {
      cap = h->msgh_size + 1024;
      h = realloc(h, cap);
      continue;
    }
    if (kr) {
      L("mach_msg %x", kr);
      continue;
    }
    mach_msg_audit_trailer_t *t = (mach_msg_audit_trailer_t *)((char *)h + round_msg(h->msgh_size));
    pid_t pid = audit_token_to_pid(t->msgh_audit);
    if (h->msgh_local_port == gCtl) {
      handle_ctl(h);
    } else if (h->msgh_id == MACH_NOTIFY_NO_SENDERS) {
      destroy_ns(h->msgh_local_port);
    } else if (h->msgh_id == SIMNS_MSG_DECLARE && h->msgh_size == sizeof(simns_name_msg_t)) {
      simns_name_msg_t *m = (simns_name_msg_t *)h;
      m->name[SIMNS_NAME_MAX - 1] = 0;
      pthread_mutex_lock(&gLock);
      declare(ns_for_port(h->msgh_local_port), m->name);
      pthread_mutex_unlock(&gLock);
    } else if ((h->msgh_id & 0x40000000) || (h->msgh_id & 0x10000000)) {
      handle_pipe(h, t->msgh_audit);
    } else {
      L("pid %d: non-pipe msg id=%x", pid, h->msgh_id);
      mach_msg_destroy(h);
    }
  }
  return NULL;
}

int main(int argc, char **argv) {
  // shared server: apps are spawned by SimRun with SIMNS_MSG_NEW_NS namespaces
  if (argc != 2 || strcmp(argv[1], "--serve")) {
    fprintf(stderr, "usage: simns --serve (run by SimRun)\n");
    return 2;
  }
  pid_t parent = getppid();
  signal(SIGTERM, on_term);
  signal(SIGINT, on_term);
  signal(SIGHUP, on_term);
  gQuiet = getenv("SIMNS_QUIET") != NULL;
  if (getenv("SIMNS_LOG")) {
    gLog = fopen(getenv("SIMNS_LOG"), "w");
  }
  mach_port_t me = mach_task_self();
  mach_port_allocate(me, MACH_PORT_RIGHT_RECEIVE, &gNS);
  mach_port_insert_right(me, gNS, gNS, MACH_MSG_TYPE_MAKE_SEND);
  gGlobal.port = gNS;
  mach_port_allocate(me, MACH_PORT_RIGHT_RECEIVE, &gCtl);
  mach_port_insert_right(me, gCtl, gCtl, MACH_MSG_TYPE_MAKE_SEND);
  mach_port_allocate(me, MACH_PORT_RIGHT_PORT_SET, &gSet);
  mach_port_move_member(me, gNS, gSet);
  mach_port_move_member(me, gCtl, gSet);
  mach_port_allocate(me, MACH_PORT_RIGHT_RECEIVE, &gReturned);
  mach_port_allocate(me, MACH_PORT_RIGHT_PORT_SET, &gIdle);
  mach_port_move_member(me, gReturned, gIdle);
  pthread_t th;
  pthread_create(&th, NULL, serve, NULL);
  pthread_t idle;
  pthread_create(&idle, NULL, idle_watch, NULL);

  // the daemons' environment: ours, in the namespace. Loaded before saying hello: SimRun may look a daemon's service up
  // (SIMNS_MSG_LOOKUP) as soon as it is ready
  int envc = 0;
  while (environ[envc]) {
    envc++;
  }
  gChildEnv = calloc(envc + 3, sizeof(char *));
  int k = 0;
  for (int i = 0; i < envc; i++) {
    if (!strncmp(environ[i], "SIMNS_", 6) || !strncmp(environ[i], "DYLD_INSERT_LIBRARIES=", 22) || !strncmp(environ[i], "XPC_SIMULATOR_LAUNCHD_NAME=", 27) || !strncmp(environ[i], "XPC_FLAGS=", 10)) {
      continue;
    }
    gChildEnv[k++] = environ[i];
  }
  gChildEnv[k++] = "XPC_SIMULATOR_LAUNCHD_NAME=dev.simrun.simns";
  gChildEnv[k++] = "XPC_FLAGS=0x0";  // sim posix_spawn would add XPC_FLAGS=0x2 (null-bootstrap mode) otherwise
  gRoot = getenv("SIMULATOR_ROOT") ? getenv("SIMULATOR_ROOT") : "";
  load_daemons();

  const char *slot = getenv("SIMNS_HOST_SLOT");
  if (!slot) {
    fprintf(stderr, "simns: no SIMNS_HOST_SLOT (run by SimRun)\n");
    return 2;
  }
  {
    mach_port_array_t ports;
    mach_msg_type_number_t n = 0;
    int i = atoi(slot);
    if (mach_ports_lookup(me, &ports, &n) == KERN_SUCCESS && i < (int)n && ports[i]) {
      simns_port_msg_t m = {0};
      m.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0) | MACH_MSGH_BITS_COMPLEX;
      m.h.msgh_size = sizeof m;
      m.h.msgh_remote_port = ports[i];
      m.h.msgh_id = SIMNS_MSG_HELLO;
      m.b.msgh_descriptor_count = 1;
      m.port.name = gCtl;
      m.port.disposition = MACH_MSG_TYPE_MAKE_SEND;
      m.port.type = MACH_MSG_PORT_DESCRIPTOR;
      kern_return_t kr = mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, 0, 1000, 0);
      L("hello -> host slot %d kr=%x; waiting for ready", i, kr);
      int wait_ms = getenv("SIMNS_HOST_WAIT") ? atoi(getenv("SIMNS_HOST_WAIT")) : 5000;
      for (int t = 0; t < wait_ms && !gReady; t += 10) {
        usleep(10000);
      }
      if (!gReady) {
        L("host helper did not send ready; continuing");
      }
    } else {
      L("SIMNS_HOST_SLOT=%s: no port in that slot", slot);
    }
  }

  L("serving (shared)");
  while (getppid() == parent) {
    sleep(1);   // the host server went away
  }
  stop_daemons();
  return 0;
}
