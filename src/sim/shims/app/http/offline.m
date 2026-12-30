// offline.m — no way out for an app that is offline or replays a recording, whatever it uses: URLSession, WebSockets,
// Network.framework, sockets, or web views, whose requests WebKit's networking process makes. This library is in that one
// too. It learns from the state of a notifyd name of the app's whether the app is offline.
//
// An app that is offline sees no network either: NWPathMonitor, SCNetworkReachability and whoever waits for connectivity
// ask Network.framework. In a Simulator process that asks the kernel for a route to the destination, and asks again when
// nwi_state_get_notify_key() is posted. So offline there is no route, and our name has it ask again.
//
// Connections to this Mac itself still work, as they do on a device in airplane mode. Names are still looked up, by
// mDNSResponder.
#include <arpa/inet.h>
#include <errno.h>
#include <notify.h>
#include <stdatomic.h>
#include <sys/socket.h>
#import "app.h"
#import "http.h"

extern const char *nwi_state_get_notify_key(void);
extern int proc_pidinfo(int pid, int flavor, uint64_t arg, void *buffer, int size);
// <net/route.h> and <sys/proc_info.h>, which the iOS SDK doesn't have
typedef struct {
  uint16_t length;
  uint8_t version, type;
  uint8_t rest[88];
} RouteMessage;
typedef struct {
  int32_t descriptor;
  uint32_t type;
} OpenFile;
enum { kRouteVersion = 5, kRouteGetSilently = 0x11, kListFiles = 1, kSocketFile = 2 };

static atomic_bool gOffline;

static BOOL IsOutside(const struct sockaddr *to) {
  if (to->sa_family == AF_INET) {
    return ntohl(((const struct sockaddr_in *)to)->sin_addr.s_addr) >> 24 != IN_LOOPBACKNET;
  }
  return to->sa_family == AF_INET6 && !IN6_IS_ADDR_LOOPBACK(&((const struct sockaddr_in6 *)to)->sin6_addr);
}

// What was connected when the network went away.
static void DropConnections(void) {
  int size = proc_pidinfo(getpid(), kListFiles, 0, NULL, 0);
  OpenFile *files = size > 0 ? malloc(size) : NULL;
  int count = files ? proc_pidinfo(getpid(), kListFiles, 0, files, size) / (int)sizeof *files : 0;
  for (int i = 0; i < count; i++) {
    struct sockaddr_storage to;
    socklen_t length = sizeof to;
    if (files[i].type == kSocketFile && !getpeername(files[i].descriptor, (struct sockaddr *)&to, &length) &&
        IsOutside((struct sockaddr *)&to)) {
      shutdown(files[i].descriptor, SHUT_RDWR);
    }
  }
  free(files);
}

static const char *Name(void) {
  static char name[64];
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    snprintf(name, sizeof name, "com.tabonx.skyroom.offline.%d", SRProcessRole() == SRRoleApp ? getpid() : SRHelpedApp());
  });
  return name;
}

void SRNetworkSetOffline(BOOL offline) {
  static int token = NOTIFY_TOKEN_INVALID;
  if (atomic_exchange(&gOffline, offline) == offline) {
    return;
  }
  if (offline) {
    DropConnections();
  }
  if (token != NOTIFY_TOKEN_INVALID || !notify_register_check(Name(), &token)) {
    notify_set_state(token, offline);
    notify_post(Name());
  }
}

// In a process that helps the app: as the app is.
static void Follow(int token) {
  uint64_t offline = 0;
  notify_get_state(token, &offline);
  if (!atomic_exchange(&gOffline, offline) && offline) {
    DropConnections();
  }
}
static BOOL Offline(void) {
  static dispatch_once_t once;
  if (SRProcessRole() != SRRoleApp) {
    dispatch_once(&once, ^{
      int token;
      if (!notify_register_dispatch(Name(), &token, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(int t) {
            Follow(t);
          })) {
        Follow(token);
      }
    });
  }
  return atomic_load(&gOffline);
}

// Here and in Write, Offline() comes last: the Objective-C runtime also writes and connects, with its lock held.
static BOOL IsRefused(const struct sockaddr *to) {
  return to && IsOutside(to) && (Offline() || (SRNetworkReplays() && !SRNetworkAddsToReplay()));
}
static int Connect(int fd, const struct sockaddr *to, socklen_t length) {
  if (IsRefused(to)) {
    errno = ENETUNREACH;
    return -1;
  }
  return connect(fd, to, length);
}
static int ConnectX(int fd, const sa_endpoints_t *ends, sae_associd_t association, unsigned flags, const struct iovec *data,
                    unsigned count, size_t *sent, sae_connid_t *connection) {
  if (ends && IsRefused(ends->sae_dstaddr)) {
    errno = ENETUNREACH;
    return -1;
  }
  return connectx(fd, ends, association, flags, data, count, sent, connection);
}

static BOOL AsksForRoute(int fd, const RouteMessage *m, size_t length) {
  struct sockaddr to;
  socklen_t size = sizeof to;
  return length > sizeof *m && length <= sizeof *m + sizeof(struct sockaddr_storage) && m->version == kRouteVersion &&
         m->type == kRouteGetSilently && !getpeername(fd, &to, &size) && to.sa_family == AF_ROUTE;
}
static ssize_t Write(int fd, const void *data, size_t length) {
  if (AsksForRoute(fd, data, length) && IsOutside((const struct sockaddr *)((const RouteMessage *)data + 1)) && Offline()) {
    errno = ESRCH;
    return -1;
  }
  return write(fd, data, length);
}
static uint32_t RegisterDispatch(const char *name, int *token, dispatch_queue_t queue, notify_handler_t handler) {
  if (name && !strcmp(name, nwi_state_get_notify_key())) {
    int ours;
    notify_register_dispatch(Name(), &ours, queue, ^(int t) {
      if (SRProcessRole() != SRRoleApp) {
        Follow(t);
      }
      handler(t);
    });
  }
  return notify_register_dispatch(name, token, queue, handler);
}

__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *replacement, *original;
} interposers[] = {
  { (const void *)Connect, (const void *)connect },
  { (const void *)ConnectX, (const void *)connectx },
  { (const void *)Write, (const void *)write },
  { (const void *)RegisterDispatch, (const void *)notify_register_dispatch },
};
