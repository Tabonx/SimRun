// simrund_proto.h — client (the simrun CLI) <-> server (SimRun.app) protocol over a Unix-domain socket. Host (macOS)
// code only.
//
// Every message is a uint32 length (host byte order) followed by a binary property list (a dictionary). A client sends
// one request per connection; `action` says what it is:
//   run         { argv: [string], env: [string], cwd: string, profile?, runtime?, device?, insert?, headless?: bool,
//                 pick?: [string], owner?: string, while?: int, named?: [string] }
//               argv[0] is an .app bundle or a sim executable (absolute, or relative to cwd); the rest are the app's
//               arguments. env is the client's environment, which the app inherits: the server adds the simulator
//               environment itself (runtime, device, data container, injected libraries). profile: the app's data
//               container to use (default: its default one); runtime: an installed iOS runtime (build, version, name
//               or RuntimeRoot; default: SimRun's); device: a device type (identifier or name; default: the runtime's);
//               insert: an extra sim dylib to inject; headless: no window until someone opens it, and the app gets
//               pasteboards of its own; pick: files and folders its document pickers choose from, with no panel
//               (docpickerhost.h); owner: the program behind the client (SROwnerOf): unless it is a terminal, the run is an
//               agent's, whose window opens behind the others; named: the names in env
//               that come from the `environment` of the MCP server's `launch`. The message carries the client's
//               stdin/stdout/stderr as SCM_RIGHTS, so the app writes straight to the client's terminal.
//               replies: { pid: int } app started, then { exit: int } app finished (raw wait(2) status), before that
//               { crash: string } if it crashed: why, as text (docs/reference.md); or
//               { error: string } launch failed. Closing the connection before { exit } terminates the app (this is how
//               Ctrl-C on the client propagates).
//               With detach: true and no descriptors, the app outlives the connection and its output goes to a log file.
//               One reply: the app as `list` describes it, plus seconds, once it is usable (it has drawn its first
//               frame and takes scripts) and, with waitFor (a locator, as JavaScript), once that is visible; or an
//               error after which no app is left running, unless the reply has its pid. timeout: seconds (default 60).
//               Closing the connection before the reply quits the app, unless SimRun itself asked (owner).
//               Of protocol 3: replaces, a launch ID: that run ends first, and this one gets its window's place. data:
//               { state?: name, ends?: [string] }: the profile gets no data or that of the saved state first, which ends its runs;
//               with `ends`, launch IDs, only those: if it has another, that is already_running. Nothing ends or is
//               lost if there is no such build, device, runtime or state, or no copy can be made of a device build. From the request
//               until the app has started, no other run gets the profile (already_running) and `retire` is refused, as with any
//               launch. An error with shown: true is in the window that was to be taken over.
//               launch: { name, args }: the system operation the app is launched for (system.md): openurl. With detach
//               the reply waits for it, and is an error, the app running, if the app didn't get it.
//   system      { instance, profile?, name: string, args?: dictionary, timeout?: number } what iOS does to an app
//               (system.md): openurl, background, push… replies as eval's, the result as JSON; a suspended app is woken
//               for it. openurl of an app that has exited launches it again as it was, and replies as relaunch does.
//   conditions  { instance: string, profile? } -> { state: foreground | background | locked, settings?: { key: value }, stays?: string,
//               privacy?: { service: right }, location?: { latitude, longitude } | { route, speed? }, date?: date }   what the app
//               runs under, however it was set: `simrun set`'s settings that aren't at their default (none: it has no such
//               settings, as a Watch app), stays: the orientation that the app keeps though the device is held in another,
//               "" if it turns or has asked for one of its own, what `simrun privacy` tells (of a suspended or busy app as it told last; none: it never has), what
//               `simrun location` has set for all apps on its runtime, and the date it was launched at. It neither counts
//               as using the app nor wakes it. From protocol 2 on
//   relaunch    { instance: string, profile?, waitFor?, timeout?, owner? } -> as run with detach. Quits the app if it is
//               still running, then repeats the request it came from, whoever made it. owner: who asks now (default: who
//               ran it). The last reply, also an error, has the launchID of the new run and replaced: that
//               of the run it repeats
//   logs        { instance: string, profile? } -> the app as `list` describes it; exit as in an error reply if it isn't
//               running any more (SimRun remembers the last 100), and no_log once a newer run has overwritten its log
//   list        -> { instances: [ { launchID, pid, title, executable, app?, bundleID?, profile?, runtime, device?, ready, headless?, log?,
//               cwd?, owner, by, attached: bool, watched: bool, started, lastUsed } ], runs: string, protocol: int }
//               launchID: this launch's alone, unlike a pid; any `instance` below takes it, and then means that one
//               or none; cwd and owner: the client's folder and the program behind it (run's owner), by: "person" or "agent"
//               headless: it has no window now; watched: a person looks at it, here or by remote control
//               attached: a client (`simrun run`, `simrun test`) waits for the app to end; runs: simrund_runs_dir()
//               log: the file the app's output goes to, unless that is a client's terminal
//   quit        { instance: string, profile?, ifUnused?: positive seconds } -> { ok: true }
//               ifUnused: only that launch ID, still unused for that long, unwatched and with no waiting command
//   screenshot  { instance: string, profile?, scale?: number } -> { png: data, scale: number } the app's screen, `scale` pixels a
//               point (default, and at most, its own).
//               instance: a launch ID, a pid, or an app (name, bundle ID or executable name), among the instances in `profile`
//               when given; an app running in several profiles needs one.
//   preview     { instance: string (a pid), height?: number, since?: number } -> { jpeg?: data, drawn: number }   a small
//               screenshot, `height` pixels high, that doesn't count as using the app (none before its first frame);
//               { unchanged: true } if the app has drawn nothing after the frame whose `drawn` is given as `since`
//   front       { instance: string, profile?, owner?: string } -> { ok: true }   its window opens and comes to the front,
//               for an agent (run's owner) behind the others. Without an owner, from an older simrun: to the front. The launch ID
//               of a run that crashed brings the window it has left
//   eval        { instance: string, profile?, source: string, snapshot?: bool, json?: bool, timeout?: number,
//               video?: string, sheet?: string }
//               run JavaScript in the app (the script module, scripting.md), waiting for the app first if it is still
//               launching. replies: { log: string } for each console line, { warning: string } for a probable mistake in
//               the script; with snapshot, { snapshot: string } (the screen as text once the script has ended and the
//               UI has settled); then { result: string } (the script's value, "" if none; with json, as JSON),
//               { exception: string, code } (it threw, or ran out of time: message and where) or an error. timeout:
//               seconds for all of it (default 60, 0: none). Closing the connection ends the script.
//               video, sheet: absolute paths of a film of the app meanwhile and of a sheet of its frames; the last reply
//               then has recording: { video?, sheet?, frames, seconds } or { error }
//   pick        { instance: string, profile?, paths?: [string], cancel?: bool, timeout?: number }   answer the app's
//               document picker as if `paths` (absolute) were chosen, or cancel it: the one open now, else the next
//               one within timeout s (default 10). -> { chosen: [string] } what the app got. Neither paths nor cancel:
//               -> { picker?: { panel, files, directories, multiple, types, extensions, name, description } } what
//               the open one asks for. instance and profile as for screenshot.
//   profiles    { app? } -> { apps: [ { id, profiles: [string] } ] }   the data containers each app has ("default" first)
//               app: a bundle ID, or the path of an .app or executable
//   state       { do: save | restore | delete, app: string, name: string, profile? } -> { id, name, profile, savedAt: date }
//               { do: list, app?: string } -> { states: [ those ] }
//               an app's data under a name (state.m). app: a running app, one that ran, a bundle ID or a path; profile:
//               default the running app's. restore quits the app if it runs, and holds the profile meanwhile.
//   runtimes    -> { runtimes: [ { name, version, build, root, current: bool } ] }   current: what SimRun runs on
//   devices     { runtime? } -> { runtime: string, devices: [ { identifier, name, width, height, scale, default: bool } ] }
//   status      -> { pid, runtime, instances: int, protocol: int }
//   remote      { enable?: bool, reset?: bool } -> { enabled, port, link?, localLink?, viewers? }   remote control
//               (remote.md): turn it on or off (kept for later launches), or make a new link (reset: the access
//               key changes, so links given out before stop working)
//   webinspector { instance: string, profile? } -> { socket: string }   where WebKit's inspectors reach the web views of
//               the apps on that one's runtime (webkit.md); starts what listens there
//   built       { products: string } -> { ok: true }   something was built in that folder: the templates (docs/launch.md) of
//               the apps there are loaded anew before the next launch asks for them
//   stop        -> { ok: true }, then SimRun quits (ending every app)
//   retire      -> { ok: true }, then SimRun quits, if nobody uses it; else an error, code in_use
// Any request can be answered with { error: string, code: string } instead. code: usage, no_such_app, ambiguous_app,
// timeout, app_exited, launch_failed, already_running, script_failed, no_log, no_such_state or failed. An app that is gone also has log
// and exit: { pid: int, process: string, reason: string, status: int | signal: string }, and after a crash
// explanation: string, why?: string, where?: string, backtrace?: [string], report?: string.
#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <fcntl.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

// The Darwin notification (notify(3)) a SimRun posts when what it answers to `list` has changed.
#define SIMRUND_CHANGED "dev.simrun.changed"
// What a SimRun can do; one that says nothing is from before 1. 1: launchID, by and watched, `front`'s owner, runs/
// 2: conditions. 3: `run`'s replaces and data. 4: data's ends
#define SIMRUND_PROTOCOL 4

// The real home directory, whatever $HOME says.
static inline const char *simrund_home(void) {
  struct passwd *pw = getpwuid(getuid());
  return pw && pw->pw_dir ? pw->pw_dir : "/tmp";
}
// What this SimRun's folders in ~/Library are called, each kind having its own (host.mk). In running/running.m.
const char *simrund_folder(void);
static inline void simrund_socket_path(char *buf, size_t n) {
  const char *o = getenv("SIMRUND_SOCKET");
  if (o) {
    snprintf(buf, n, "%s", o);
    return;
  }
  snprintf(buf, n, "%s/Library/Developer/%s/simrund.sock", simrund_home(), simrund_folder());
}
// The SimRun that serves a socket holds a lock on <socket>.serving for as long as it lives. A refused connection alone
// doesn't tell that there is none: macOS refuses them too while more wait than listen() allowed.
static inline int simrund_serving_lock(const char *socket_path, int command, struct flock *lock) {
  char path[1100];
  snprintf(path, sizeof path, "%s.serving", socket_path);
  int fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
  *lock = (struct flock){ .l_type = F_WRLCK, .l_whence = SEEK_SET };
  if (fd >= 0 && fcntl(fd, command, lock)) {
    close(fd);
    return -1;
  }
  return fd;
}
// Whether it is this process from now on.
static inline int simrund_serve(const char *socket_path) {
  struct flock lock;
  return simrund_serving_lock(socket_path, F_SETLK, &lock) >= 0;   // open until the process ends
}
static inline int simrund_is_served(const char *socket_path) {
  struct flock lock;
  int fd = simrund_serving_lock(socket_path, F_GETLK, &lock);
  if (fd >= 0) {
    close(fd);
  }
  return fd >= 0 && lock.l_type != F_UNLCK;
}
// There from a `simrun stop` until a SimRun serves the socket again: the interface leaves it stopped then (interface/phoneserver.m).
static inline void simrund_stopped_path(char *buf, size_t n) {
  simrund_socket_path(buf, n);
  strlcat(buf, ".stopped", n);
}
// Where a runtime's web inspector daemon listens: webinspector-<build>.sock next to SimRun's socket.
static inline void simrund_webinspector_path(const char *build, char *buf, size_t n) {
  simrund_socket_path(buf, n);
  char *slash = strrchr(buf, '/');
  size_t dir = slash ? (size_t)(slash + 1 - buf) : 0;
  snprintf(buf + dir, n - dir, "webinspector-%s.sock", build);
}
// Unix socket paths are limited to sizeof(sun_path) - 1 (103) bytes; a longer SIMRUND_SOCKET would be silently
// truncated by strlcpy (and the truncated file then left behind). Returns 0 if the path fits.
static inline int simrund_socket_addr(const char *path, struct sockaddr_un *a) {
  memset(a, 0, sizeof *a);
  a->sun_family = AF_UNIX;
  if (strlen(path) >= sizeof a->sun_path) {
    fprintf(stderr, "simrun: socket path too long (max %zu bytes): %s\n", sizeof a->sun_path - 1, path);
    return -1;
  }
  strlcpy(a->sun_path, path, sizeof a->sun_path);
  return 0;
}
static inline void simrund_log_path(char *buf, size_t n) {
  const char *o = getenv("SIMRUND_LOG");
  if (o) {
    snprintf(buf, n, "%s", o);
    return;
  }
  char dir[1024];
  snprintf(dir, sizeof dir, "%s/Library/Logs/%s", simrund_home(), simrund_folder());
  mkdir(dir, 0755);
  snprintf(buf, n, "%s/simrund.log", dir);
}

static inline void simrund_beside_log(const char *name, char *buf, size_t n) {
  simrund_log_path(buf, n);
  char *slash = strrchr(buf, '/');
  size_t dir = slash ? (size_t)(slash + 1 - buf) : 0;
  snprintf(buf + dir, n - dir, "%s", name);
}
// Where SimRun keeps what it found out about apps that crashed (docs/reference.md).
static inline void simrund_crash_dir(char *buf, size_t n) {
  simrund_beside_log("crashes", buf, n);
}
// Where it keeps the last 50 runs and the last 50 of a person's before them, for other processes to read, also once
// it has quit: <launchID>.plist, a dictionary with what `list` says of the app that doesn't change, and
//   server: its SimRun's pid; repository?, branch?, root?, folder?: what was checked out where it was run from (SRWorkTreeOf); built?: the date of its executable
// and, once it has ended (a run without that whose server is gone has ended with it):
//   ended: date; exit: as in an error reply; crashed: bool; and after a crash, a moment later, exit.why, exit.where
// <launchID>.jpeg is the last picture of its screen, if it had drawn one and wasn't ended by its SimRun quitting.
static inline void simrund_runs_dir(char *buf, size_t n) {
  simrund_beside_log("runs", buf, n);
}
// Where it keeps which builds of an app have run: <bundle ID>.plist, { path of the .app: date of its last launch }.
static inline void simrund_builds_dir(char *buf, size_t n) {
  simrund_beside_log("builds", buf, n);
}

static inline int simrund_write_all(int fd, const void *p, size_t n) {
  while (n) {
    ssize_t w = write(fd, p, n);
    if (w <= 0) {
      return -1;
    }
    p = (const char *)p + w;
    n -= (size_t)w;
  }
  return 0;
}
static inline int simrund_read_all(int fd, void *p, size_t n) {
  while (n) {
    ssize_t r = read(fd, p, n);
    if (r <= 0) {
      return -1;
    }
    p = (char *)p + r;
    n -= (size_t)r;
  }
  return 0;
}

// Sends one message; if fds != NULL, attaches nfds descriptors to it.
static inline int simrund_send(int sock, CFDictionaryRef dict, const int *fds, int nfds) {
  CFDataRef data = CFPropertyListCreateData(NULL, dict, kCFPropertyListBinaryFormat_v1_0, 0, NULL);
  if (!data) {
    return -1;
  }
  uint32_t len = (uint32_t)CFDataGetLength(data);
  int rc;
  if (fds && nfds > 0) {
    struct iovec iov = { &len, sizeof len };
    char ctl[CMSG_SPACE(sizeof(int) * 3)] = {0};
    struct msghdr mh = { .msg_iov = &iov, .msg_iovlen = 1, .msg_control = ctl, .msg_controllen = (socklen_t)CMSG_SPACE(sizeof(int) * nfds) };
    struct cmsghdr *c = CMSG_FIRSTHDR(&mh);
    c->cmsg_level = SOL_SOCKET;
    c->cmsg_type = SCM_RIGHTS;
    c->cmsg_len = (socklen_t)CMSG_LEN(sizeof(int) * nfds);
    memcpy(CMSG_DATA(c), fds, sizeof(int) * nfds);
    rc = sendmsg(sock, &mh, 0) == (ssize_t)sizeof len ? 0 : -1;
  } else {
    rc = simrund_write_all(sock, &len, sizeof len);
  }
  if (rc == 0) {
    rc = simrund_write_all(sock, CFDataGetBytePtr(data), len);
  }
  CFRelease(data);
  return rc;
}

// Receives one message (caller releases). Received descriptors (if any) go to fds[0..*nfds), up to 3.
static inline CFDictionaryRef simrund_recv(int sock, int *fds, int *nfds) {
  uint32_t len = 0;
  struct iovec iov = { &len, sizeof len };
  char ctl[CMSG_SPACE(sizeof(int) * 3)] = {0};
  struct msghdr mh = { .msg_iov = &iov, .msg_iovlen = 1, .msg_control = ctl, .msg_controllen = sizeof ctl };
  ssize_t r = recvmsg(sock, &mh, MSG_WAITALL);
  if (nfds) {
    *nfds = 0;
  }
  if (r != (ssize_t)sizeof len) {
    return NULL;
  }
  for (struct cmsghdr *c = CMSG_FIRSTHDR(&mh); c; c = CMSG_NXTHDR(&mh, c)) {
    if (c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS && fds && nfds) {
      int n = (int)((c->cmsg_len - CMSG_LEN(0)) / sizeof(int));
      if (n > 3) {
        n = 3;
      }
      memcpy(fds, CMSG_DATA(c), sizeof(int) * n);
      *nfds = n;
    }
  }
  if (len == 0 || len > (64u << 20)) {
    return NULL;
  }
  UInt8 *buf = malloc(len);
  if (simrund_read_all(sock, buf, len)) {
    free(buf);
    return NULL;
  }
  CFDataRef data = CFDataCreateWithBytesNoCopy(NULL, buf, len, kCFAllocatorMalloc);
  CFPropertyListRef pl = CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL);
  CFRelease(data);
  if (pl && CFGetTypeID(pl) != CFDictionaryGetTypeID()) {
    CFRelease(pl);
    pl = NULL;
  }
  return (CFDictionaryRef)pl;
}
