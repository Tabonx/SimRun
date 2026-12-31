// skyroomd_proto.h — client (the skyroom CLI) <-> server (SkyRoom.app) protocol over a Unix-domain socket. Host (macOS)
// code only.
//
// Every message is a uint32 length (host byte order) followed by a binary property list (a dictionary). A client sends
// one request per connection; `action` says which. src/host/skyroomd/server/requests.m has them all, with their fields and replies.
//
// Any request can be answered with { error: string, code: string } instead. code: usage (a missing field or one of a wrong type, too),
// no_such_app, ambiguous_app, timeout, app_exited, launch_failed, already_running, script_failed, no_log, no_such_state, in_use or
// failed. An app that is gone also has log and exit: { pid: int, process: string, reason: string, status: int | signal: string }, and
// after a crash explanation: string, why?: string, where?: string, backtrace?: [string], report?: string.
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

// The Darwin notification (notify(3)) a SkyRoom posts when what it answers to `list` has changed.
#define SKYROOMD_CHANGED "com.tabonx.skyroom.changed"
// Goes up only when an older peer would misread a message, not when a field or a request is added. A server with another number
// is another version, whose runs are only listed.
#define SKYROOMD_PROTOCOL 4

// The real home directory, whatever $HOME says.
static inline const char *skyroomd_home(void) {
  struct passwd *pw = getpwuid(getuid());
  return pw && pw->pw_dir ? pw->pw_dir : "/tmp";
}
// What this SkyRoom's folders in ~/Library are called, each kind having its own (host.mk). In running/running.m.
const char *skyroomd_folder(void);
static inline void skyroomd_socket_path(char *buf, size_t n) {
  const char *o = getenv("SKYROOMD_SOCKET");
  if (o) {
    snprintf(buf, n, "%s", o);
    return;
  }
  snprintf(buf, n, "%s/Library/Developer/%s/skyroomd.sock", skyroomd_home(), skyroomd_folder());
}
static inline void skyroomd_data_path(char *buf, size_t n) {
  const char *o = getenv("SKYROOM_DATA");
  if (o) {
    snprintf(buf, n, "%s", o);
    return;
  }
  snprintf(buf, n, "%s/Library/Developer/%s/data", skyroomd_home(), skyroomd_folder());
}
// The SkyRoom that serves a socket holds a lock on <socket>.serving for as long as it lives. A refused connection alone
// doesn't tell that there is none: macOS refuses them too while more wait than listen() allowed.
static inline int skyroomd_serving_lock(const char *socket_path, int command, struct flock *lock) {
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
static inline int skyroomd_serve(const char *socket_path) {
  struct flock lock;
  return skyroomd_serving_lock(socket_path, F_SETLK, &lock) >= 0;   // open until the process ends
}
static inline int skyroomd_is_served(const char *socket_path) {
  struct flock lock;
  int fd = skyroomd_serving_lock(socket_path, F_GETLK, &lock);
  if (fd >= 0) {
    close(fd);
  }
  return fd >= 0 && lock.l_type != F_UNLCK;
}
// Where a runtime's web inspector daemon listens: webinspector-<build>.sock next to SkyRoom's socket.
static inline void skyroomd_webinspector_path(const char *build, char *buf, size_t n) {
  skyroomd_socket_path(buf, n);
  char *slash = strrchr(buf, '/');
  size_t dir = slash ? (size_t)(slash + 1 - buf) : 0;
  snprintf(buf + dir, n - dir, "webinspector-%s.sock", build);
}
// Unix socket paths are limited to sizeof(sun_path) - 1 (103) bytes; a longer SKYROOMD_SOCKET would be silently
// truncated by strlcpy (and the truncated file then left behind). Returns 0 if the path fits.
static inline int skyroomd_socket_addr(const char *path, struct sockaddr_un *a) {
  memset(a, 0, sizeof *a);
  a->sun_family = AF_UNIX;
  if (strlen(path) >= sizeof a->sun_path) {
    fprintf(stderr, "skyroom: socket path too long (max %zu bytes): %s\n", sizeof a->sun_path - 1, path);
    return -1;
  }
  strlcpy(a->sun_path, path, sizeof a->sun_path);
  return 0;
}
static inline void skyroomd_log_path(char *buf, size_t n) {
  const char *o = getenv("SKYROOMD_LOG");
  if (o) {
    snprintf(buf, n, "%s", o);
    return;
  }
  char dir[1024];
  snprintf(dir, sizeof dir, "%s/Library/Logs/%s", skyroomd_home(), skyroomd_folder());
  mkdir(dir, 0755);
  snprintf(buf, n, "%s/skyroomd.log", dir);
}

static inline void skyroomd_beside_log(const char *name, char *buf, size_t n) {
  skyroomd_log_path(buf, n);
  char *slash = strrchr(buf, '/');
  size_t dir = slash ? (size_t)(slash + 1 - buf) : 0;
  snprintf(buf + dir, n - dir, "%s", name);
}
// Where SkyRoom keeps what it found out about apps that crashed (docs/reference.md).
static inline void skyroomd_crash_dir(char *buf, size_t n) {
  skyroomd_beside_log("crashes", buf, n);
}
// Where it keeps the last 50 runs and the last 50 of a person's before them, for other processes to read, also once
// it has quit: <launchID>.plist, a dictionary with what `list` says of the app that doesn't change, and
//   server: its SkyRoom's pid; repository?, branch?, root?, folder?: what was checked out where it was run from (SRWorkTreeOf); built?: the date of its executable
// and, once it has ended (a run without that whose server is gone has ended with it):
//   ended: date; exit: as in an error reply; crashed: bool; and after a crash, a moment later, exit.why, exit.where
// <launchID>.jpeg is the last picture of its screen, if it had drawn one and wasn't ended by its SkyRoom quitting.
static inline void skyroomd_runs_dir(char *buf, size_t n) {
  skyroomd_beside_log("runs", buf, n);
}
// Where it keeps which builds of an app have run: <bundle ID>.plist, { path of the .app: date of its last launch }.
static inline void skyroomd_builds_dir(char *buf, size_t n) {
  skyroomd_beside_log("builds", buf, n);
}

static inline int skyroomd_write_all(int fd, const void *p, size_t n) {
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
static inline int skyroomd_read_all(int fd, void *p, size_t n) {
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
static inline int skyroomd_send(int sock, CFDictionaryRef dict, const int *fds, int nfds) {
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
    rc = skyroomd_write_all(sock, &len, sizeof len);
  }
  if (rc == 0) {
    rc = skyroomd_write_all(sock, CFDataGetBytePtr(data), len);
  }
  CFRelease(data);
  return rc;
}

// Receives one message (caller releases). Received descriptors (if any) go to fds[0..*nfds), up to 3.
static inline CFDictionaryRef skyroomd_recv(int sock, int *fds, int *nfds) {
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
  if (skyroomd_read_all(sock, buf, len)) {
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
