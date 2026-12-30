// webinspectord.dylib — loaded into the runtime's own webinspectord (simns inserts it: SIMNS_DAEMON_INSERT). It gives it
// the socket that launchd_sim would, on which WebKit's inspectors reach the web views of apps (docs/webkit.md).
#import <Foundation/Foundation.h>
#include <errno.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

extern int launch_activate_socket(const char *name, int **fds, size_t *count);

static int Problem(const char *path) {
  int error = errno;
  fprintf(stderr, "[webinspectord.dylib] no socket at %s: %s\n", path, strerror(error));
  return error;
}

static int ActivateSocket(const char *name, int **fds, size_t *count) {
  struct sockaddr_un address = { .sun_family = AF_UNIX };
  const char *path = getenv("SKYROOM_WEBINSPECTOR") ?: "";
  if (strlcpy(address.sun_path, path, sizeof address.sun_path) >= sizeof address.sun_path) {
    errno = ENAMETOOLONG;
    return Problem(path);
  }
  unlink(path);
  signal(SIGPIPE, SIG_IGN);   // a client may leave while it is told something
  // webinspectord ends itself when its last client leaves, for launchd to start it with the next: `stay` never leaves
  int listener = socket(AF_UNIX, SOCK_STREAM, 0), stay = socket(AF_UNIX, SOCK_STREAM, 0);
  if (bind(listener, (struct sockaddr *)&address, sizeof address) || listen(listener, 8) ||
      connect(stay, (struct sockaddr *)&address, sizeof address)) {
    return Problem(path);
  }
  NSData *hello = [NSPropertyListSerialization dataWithPropertyList:@{
    @"__selector": @"_rpc_reportIdentifier:", @"__argument": @{ @"WIRConnectionIdentifierKey": @"com.tabonx.skyroom.stay" },
  } format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
  uint32_t length = htonl(hello.length);
  write(stay, &length, sizeof length);
  write(stay, hello.bytes, hello.length);
  *fds = malloc(sizeof **fds);
  **fds = listener;
  *count = 1;
  return 0;
}

__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *new, *old; } kInterpose[] = {
  { ActivateSocket, launch_activate_socket },
};
