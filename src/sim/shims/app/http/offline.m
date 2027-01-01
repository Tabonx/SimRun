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
#include <netdb.h>
#include <notify.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <sys/socket.h>
#import "app.h"
#import "http.h"

extern const char *nwi_state_get_notify_key(void);
extern int connect_nocancel(int fd, const struct sockaddr *to, socklen_t length) __asm("_connect$NOCANCEL");   // .NET's
extern const char *dyld_image_path_containing_address(const void *address);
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
  const struct in6_addr *six = &((const struct sockaddr_in6 *)to)->sin6_addr;
  if (to->sa_family == AF_INET6 && IN6_IS_ADDR_V4MAPPED(six)) {
    return six->s6_addr[12] != IN_LOOPBACKNET;
  }
  if (to->sa_family == AF_INET) {
    return ntohl(((const struct sockaddr_in *)to)->sin_addr.s_addr) >> 24 != IN_LOOPBACKNET;
  }
  return to->sa_family == AF_INET6 && !IN6_IS_ADDR_LOOPBACK(six);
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

// Where the app's own sockets went, not those of the system's libraries.
static struct sockaddr_storage gPeers[16];
static int gPeerCount;
static os_unfair_lock gPeersLock = OS_UNFAIR_LOCK_INIT;
static void NotePeer(int fd, const struct sockaddr *to, const void *caller) {
  int type = 0;
  socklen_t size = sizeof type;
  size_t length = to->sa_family == AF_INET ? sizeof(struct sockaddr_in) : sizeof(struct sockaddr_in6);
  if ((to->sa_family != AF_INET && to->sa_family != AF_INET6) || getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &size) || type != SOCK_STREAM) {
    return;
  }
  const char *path = dyld_image_path_containing_address(caller);
  if (!path || strstr(path, "/RuntimeRoot/")) {
    return;
  }
  os_unfair_lock_lock(&gPeersLock);
  BOOL known = NO;
  for (int i = 0; i < gPeerCount; i++) {
    known = known || !memcmp(&gPeers[i], to, length);
  }
  if (!known && gPeerCount < (int)(sizeof gPeers / sizeof *gPeers)) {
    memcpy(&gPeers[gPeerCount++], to, length);
  }
  os_unfair_lock_unlock(&gPeersLock);
}
NSArray<NSString *> *SRNetworkPeers(void) {
  struct sockaddr_storage peers[sizeof gPeers / sizeof *gPeers];
  os_unfair_lock_lock(&gPeersLock);
  int count = gPeerCount;
  memcpy(peers, gPeers, sizeof peers);
  os_unfair_lock_unlock(&gPeersLock);
  NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
  for (int i = 0; i < count; i++) {
    char host[NI_MAXHOST], port[NI_MAXSERV];
    if (!getnameinfo((struct sockaddr *)&peers[i], peers[i].ss_len, host, sizeof host, port, sizeof port, NI_NUMERICHOST | NI_NUMERICSERV)) {
      [names addObject:[NSString stringWithFormat:strchr(host, ':') ? @"[%s]:%s" : @"%s:%s", host, port]];
    }
  }
  return names.array;
}

static int Connected(int result, int fd, const struct sockaddr *to, const void *caller) {
  int error = errno;
  if (to && (!result || error == EINPROGRESS)) {
    NotePeer(fd, to, caller);
  }
  errno = error;
  return result;
}
static int Connect(int fd, const struct sockaddr *to, socklen_t length) {
  if (IsRefused(to)) {
    errno = ENETUNREACH;
    return -1;
  }
  return Connected(connect(fd, to, length), fd, to, __builtin_return_address(0));
}
static int ConnectNoCancel(int fd, const struct sockaddr *to, socklen_t length) {
  if (IsRefused(to)) {
    errno = ENETUNREACH;
    return -1;
  }
  return Connected(connect_nocancel(fd, to, length), fd, to, __builtin_return_address(0));
}
static int ConnectX(int fd, const sa_endpoints_t *ends, sae_associd_t association, unsigned flags, const struct iovec *data,
                    unsigned count, size_t *sent, sae_connid_t *connection) {
  const struct sockaddr *to = ends ? ends->sae_dstaddr : NULL;
  if (IsRefused(to)) {
    errno = ENETUNREACH;
    return -1;
  }
  return Connected(connectx(fd, ends, association, flags, data, count, sent, connection), fd, to, __builtin_return_address(0));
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
  { (const void *)ConnectNoCancel, (const void *)connect_nocancel },
  { (const void *)ConnectX, (const void *)connectx },
  { (const void *)Write, (const void *)write },
  { (const void *)RegisterDispatch, (const void *)notify_register_dispatch },
};
