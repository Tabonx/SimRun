// offline.m — no way out for an app that is offline or replays a recording: http.m answers its URLSessions, but not
// WebSockets, Network.framework, sockets or web views, whose requests WebKit's networking process makes. This library is
// in that one too, with the app's environment, so there the launch options hold, not what a script sets later.
//
// Connections to this Mac itself still work, as they do on a device in airplane mode. Names are still looked up, by
// mDNSResponder.
#include <arpa/inet.h>
#include <errno.h>
#include <sys/socket.h>
#import "app.h"
#import "http.h"

static BOOL Closed(void) {
  if (getenv("NETWORK_DISABLE")) {
    return NO;
  }
  const char *conditions = getenv("NETWORK_CONDITIONS");
  BOOL offline = SRModuleOn(SRModuleNetwork) ? SRNetworkGetConditions().offline : conditions && !strcmp(conditions, "offline");
  return offline || (SRNetworkReplays() && !SRNetworkAddsToReplay());
}
static BOOL IsRefused(const struct sockaddr *to) {
  if (!to || !Closed()) {
    return NO;
  }
  if (to->sa_family == AF_INET) {
    return ntohl(((const struct sockaddr_in *)to)->sin_addr.s_addr) >> 24 != IN_LOOPBACKNET;
  }
  return to->sa_family == AF_INET6 && !IN6_IS_ADDR_LOOPBACK(&((const struct sockaddr_in6 *)to)->sin6_addr);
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

__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *replacement, *original;
} interposers[] = {
  { (const void *)Connect, (const void *)connect },
  { (const void *)ConnectX, (const void *)connectx },
};
