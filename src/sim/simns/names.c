// simns — minimal launchd_sim replacement (SIM platform). SkyRoom runs it as `simns --serve`.
// Serves the launchd XPC-pipe protocol on namespace ports that become the apps' TASK_BOOTSTRAP_PORT.
// Sim libxpc only checks that XPC_SIMULATOR_LAUNCHD_NAME is set and then uses the bootstrap special port.
//   request: msgh_id 0x40000000|routine (wants reply) / 0x10000000|routine, body = serialized xpc dictionary
//   routines: 204 register {name,port}  206 check_in {name}->{port:recv}  207 look_up {name}->{port}  712 attrs {pid} (none)
//             403/406 event publisher (notifyd)   804 endpoint lookup {name}->{port}   805 listener check-in {name}->{port:recv}
// Control port (simns_proto.h): SkyRoom registers names (host-side sim2host services) and makes per-app namespaces.
// Env: SIMNS_SIMBOX (the path of simbox, by way of which daemons start: loading.h), SIMNS_HOST_SLOT (mach_ports_lookup slot of SkyRoom's port; simns sends SIMNS_MSG_HELLO with the control port
//      there and waits for SIMNS_MSG_READY), SIMNS_LOG, SIMNS_QUIET.
#include "simns.h"
#include <dispatch/dispatch.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <errno.h>

extern int xpc_receive_mach_msg(void *dmsg, void *a, void *b, void *c, xpc_object_t *out);
extern void *dispatch_mach_msg_create(mach_msg_header_t *msg, size_t size, void *destructor, mach_msg_header_t **ptr);
extern int xpc_pipe_routine_reply(xpc_object_t reply);
extern char **environ;

char **gChildEnv;   // base environment for children (set in main)
ns_t gGlobal;
static ns_t *gApps, *gContainers;
pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static mach_port_t gNS, gCtl, gSet;
static FILE *gLog;
static int gQuiet;
static volatile int gReady;

void L(const char *fmt, ...) {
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
// A PID can already belong to another app. The kernel checks the process generation in the audit token too.
static int still_running(audit_token_t *token) {
  char path[4096];
  return proc_pidpath_audittoken(token, path, sizeof path) > 0;
}
ns_t *ns_for_pid(pid_t pid) {   // caller holds gLock
  for (ns_t *n = gApps; n; n = n->next) {
    for (size_t i = 0; i < n->count; i++) {
      if (audit_token_to_pid(n->members[i]) == pid && still_running(&n->members[i])) {
        return n;
      }
    }
  }
  return NULL;
}
static void ns_note(ns_t *n, audit_token_t asker) {   // caller holds gLock
  pid_t app = audit_token_to_pid(n->app);
  if (!app || app == audit_token_to_pid(asker)) {   // exec changes the token
    n->app = asker;
  }
  for (size_t i = 0; i < n->count; i++) {
    if (audit_token_to_pid(n->members[i]) == audit_token_to_pid(asker)) {
      n->members[i] = asker;
      return;
    }
  }
  // Prune only when a new process joins, not on every lookup.
  size_t live = 0;
  for (size_t i = 0; i < n->count; i++) {
    if (still_running(&n->members[i])) {
      n->members[live++] = n->members[i];
    }
  }
  if (live == n->count) {
    audit_token_t *members = realloc(n->members, (live + 1) * sizeof *members);
    if (!members) {
      return;
    }
    n->members = members;
  }
  n->members[live] = asker;
  n->count = live + 1;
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
void declare(ns_t *n, const char *name) {   // caller holds gLock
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
  daemon_checkin(n, name, r);
  return r;
}
// The lookup helpers borrow the send right while the caller holds gLock.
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
  for (; n && !p; n = n->outer) {
    p = lookup_in(n, name, flags);
  }
  return p;
}
// A per-PID service (BOOTSTRAP_PER_PID_SERVICE), which many processes check in under one name, e.g. every app's
// accessibility server: found by name and process ID in whichever namespace it is, so apps reach each other's.
static void per_pid_name(char *out, size_t size, const char *name, pid_t pid) {
  snprintf(out, size, "%s#%d", name, pid);
}
static mach_port_t lookup_per_pid(const char *name) {
  mach_port_t p = lookup_in(&gGlobal, name, NULL);
  for (ns_t *n = gApps; n && !p; n = n->next) {
    p = lookup_in(n, name, NULL);
  }
  return p;
}
void free_entries(entry_t *e) {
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

static void on_term(int sig) {
  stop_daemons();
  _exit(128 + sig);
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
    ns_note(n, asker);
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
        pthread_mutex_lock(&gLock);
        int hidden = daemon_hidden(n, name, who, pid);
        int here = n != &gGlobal && lookup_in(n, name, NULL);
        pthread_mutex_unlock(&gLock);
        ns_t *at = hidden || here ? n : ensure_daemon(n, name);
        uint32_t fl = 0;
        const uint8_t *instance = xpc_dictionary_get_uuid(msg, "instance");
        pthread_mutex_lock(&gLock);
        entry_t *own = instance ? job_entry(0, instance, name) : NULL;
        mach_port_t p = own ? own->send : hidden ? MACH_PORT_NULL : per_pid[0] ? lookup_per_pid(name) : lookup(at, name, &fl);
        if (p && reply) {
          xpc_dictionary_set_mach_send(reply, "port", p);
        }
        pthread_mutex_unlock(&gLock);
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
        if (reply && !p) {
          xpc_dictionary_set_int64(reply, "error", routine == 207 ? 1102 : 3);
        } else if (reply && routine == 804) {
          xpc_dictionary_set_bool(reply, "non-launching", false);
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
  daemons_leave(c);
  pthread_mutex_lock(&gLock);
  ns_t **p = &gContainers;
  while (*p != c) {
    p = &(*p)->next;
  }
  *p = c->next;
  free_entries(c->entries);
  pthread_mutex_unlock(&gLock);
  mach_port_mod_refs(mach_task_self(), c->port, MACH_PORT_RIGHT_RECEIVE, -1);
  mach_port_deallocate(mach_task_self(), c->port);
  free(c->members);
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
      pthread_mutex_lock(&gLock);
      mach_port_t p = lookup_in(&gGlobal, m->name, NULL);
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
      pthread_mutex_unlock(&gLock);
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
  free(n->members);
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
  // shared server: apps are spawned by SkyRoom with SIMNS_MSG_NEW_NS namespaces
  if (argc != 2 || strcmp(argv[1], "--serve")) {
    fprintf(stderr, "usage: simns --serve (run by SkyRoom)\n");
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
  pthread_t th;
  pthread_create(&th, NULL, serve, NULL);

  // the daemons' environment: ours, in the namespace. Loaded before saying hello: SkyRoom may look a daemon's service up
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
  gChildEnv[k++] = "XPC_SIMULATOR_LAUNCHD_NAME=com.tabonx.skyroom.simns";
  gChildEnv[k++] = "XPC_FLAGS=0x0";  // sim posix_spawn would add XPC_FLAGS=0x2 (null-bootstrap mode) otherwise
  load_daemons();

  const char *slot = getenv("SIMNS_HOST_SLOT");
  if (!slot) {
    fprintf(stderr, "simns: no SIMNS_HOST_SLOT (run by SkyRoom)\n");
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
