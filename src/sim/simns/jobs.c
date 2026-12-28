// Jobs that runningboardd submits (OSLaunchdJob).
#include "simns.h"
#include "loading.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/wait.h>
#include <signal.h>
#include <errno.h>
#include <sys/event.h>
#include <uuid/uuid.h>

extern int proc_pidpath(int pid, void *buf, uint32_t size);
typedef void *xpc_pipe_t;
extern xpc_pipe_t xpc_pipe_create_from_port(mach_port_t, uint32_t);
extern int xpc_pipe_simpleroutine(xpc_pipe_t, xpc_object_t);

struct job {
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
};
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
job_t *job_with_pid(ns_t *asker, pid_t pid) {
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
  if (j->monitor) {
    mach_port_deallocate(mach_task_self(), j->monitor);
  }
  if (j->rearm) {
    xpc_release(j->rearm);
  }
  free(j->path);
  free(j->label);
  free(j);
}
void jobs_leave(ns_t *n) {   // caller holds gLock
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
  // Another request can replace the monitor or restart the job as soon as we unlock.
  xpc_pipe_t pipe = j->monitor ? xpc_pipe_create_from_port(j->monitor, 0) : NULL;
  pid_t pid = j->pid;
  pthread_mutex_unlock(&gLock);
  L("job %s (pid %d) ended, status 0x%x", j->label, pid, status);
  if (pipe) {
    xpc_pipe_simpleroutine(pipe, d);
    xpc_release(pipe);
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
  for (int i = 0; i < own; i++) {
    free(env[i]);
  }
  free(env);
  free(argv);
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
  if (j->monitor) {
    mach_port_deallocate(mach_task_self(), j->monitor);
  }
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
  if (!n || (asker != &gGlobal && n != asker) || !is_shell(name)) {
    return NULL;
  }
  snprintf(label, sizeof label, "com.apple.%s", name);
  xpc_object_t spec = xpc_dictionary_create(NULL, NULL, 0);
  job_t *j = job_new(n, 1, label, path, spec);
  xpc_release(spec);
  j->pid = pid;
  j->app = audit_token_to_pid(n->app);
  job_run(j);
  return j;
}
// chronod wants the widgets of every app there is.
static int in_app(ns_t *n, const char *path) {
  char app[4096] = "", real[PATH_MAX] = "";
  if (proc_pidpath_audittoken(&n->app, app, sizeof app) <= 0) {
    return 0;
  }
  char *name = strrchr(app, '/');
  return name && realpath(path, real) && !strncmp(real, app, name + 1 - app);
}
// Answers a launchd job routine, or returns an errno.
int handle_job(uint32_t routine, xpc_object_t msg, xpc_object_t reply, ns_t *ns, audit_token_t asker) {   // caller holds gLock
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
      j->app = audit_token_to_pid(ns->app);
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
      j->app = audit_token_to_pid(n->app);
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
entry_t *job_entry(pid_t pid, const uint8_t *instance, const char *name) {   // caller holds gLock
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
