// Shared by the namespace server, on-demand daemons and RunningBoard jobs.
#pragma once
#include "simns_proto.h"
#include <pthread.h>
#include <spawn.h>
#include <xpc/xpc.h>

static inline pid_t audit_token_to_pid(audit_token_t t) {
  return (pid_t)t.val[5];
}

extern void xpc_dictionary_set_mach_send(xpc_object_t, const char *, mach_port_t);
extern void xpc_dictionary_set_mach_recv(xpc_object_t, const char *, mach_port_t);
extern mach_port_t xpc_dictionary_copy_mach_send(xpc_object_t, const char *);
extern int posix_spawnattr_setspecialport_np(posix_spawnattr_t *, mach_port_t, int);
extern int proc_pidpath_audittoken(audit_token_t *token, void *buf, uint32_t size);
extern int proc_name(int pid, void *buf, uint32_t size);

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
// the app's data container, with the daemons the container has to itself.
typedef struct ns {
  mach_port_t port;
  entry_t *entries;
  audit_token_t app;      // the first caller, never replaced by one of its helpers
  audit_token_t *members;
  size_t count;
  struct ns *outer;       // where to look next
  char *home;             // a container's: its path
  int apps;               // a container's: how many namespaces are in it
  struct ns *next;
} ns_t;

// names.c
extern ns_t gGlobal;
extern char **gChildEnv;
extern pthread_mutex_t gLock;   // namespaces, their entries and jobs
void L(const char *fmt, ...);
ns_t *ns_for_pid(pid_t pid);
void declare(ns_t *n, const char *name);
void free_entries(entry_t *e);

// daemons.c
void load_daemons(void);
int is_shell(const char *name);
int daemon_hidden(ns_t *n, const char *name, const char *who, pid_t pid);
ns_t *ensure_daemon(ns_t *n, const char *name);
void daemon_checkin(ns_t *n, const char *name, mach_port_t r);
void stop_daemons(void);
void *stop_idle_daemons(void *arg);
void daemons_leave(ns_t *c);

// jobs.c, caller holds gLock
typedef struct job job_t;
job_t *job_with_pid(ns_t *asker, pid_t pid);
void jobs_leave(ns_t *n);
entry_t *job_entry(pid_t pid, const uint8_t *instance, const char *name);
int handle_job(uint32_t routine, xpc_object_t msg, xpc_object_t reply, ns_t *ns, audit_token_t asker);
