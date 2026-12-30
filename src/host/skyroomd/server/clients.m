// clients.m — listening for `skyroom`'s requests on the socket (server.h, skyroomd_proto.h). requests.m has what they are.
#import "server.h"
#import "requests.h"

static const struct timeval kRequestTakes = { .tv_sec = 30 };   // between two parts of it; a client sends all at once

@implementation SRServer (Clients)
- (BOOL)startListening {
  char path[1024];
  skyroomd_socket_path(path, sizeof path);
  _socketPath = @(path);
  [NSFileManager.defaultManager createDirectoryAtPath:_socketPath.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  struct sockaddr_un a;
  if (skyroomd_socket_addr(path, &a)) {
    exit(2);
  }
  if (!skyroomd_serve(path)) {
    LOG(@"another instance is serving %s", path);
    return NO;
  }
  unlink(path);
  _listenFd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (bind(_listenFd, (struct sockaddr *)&a, sizeof a) || listen(_listenFd, SOMAXCONN)) {
    LOG(@"bind %s: %s", path, strerror(errno));
    return NO;
  }
  chmod(path, 0600);
  _listenSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, _listenFd, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(_listenSource, ^{
    int c = accept(self->_listenFd, NULL, NULL);
    if (c >= 0) {
      [self readRequestFrom:c];
    }
  });
  dispatch_resume(_listenSource);
  LOG(@"serving %s", path);
  return YES;
}

- (void)stopListening {
  if (_listenSource) {
    unlink(_socketPath.fileSystemRepresentation);
    dispatch_source_cancel(_listenSource);
    _listenSource = nil;
  }
}

- (void)readRequestFrom:(int)c {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &kRequestTakes, sizeof kRequestTakes);
    int fds[3] = { -1, -1, -1 }, nfds = 0;
    NSDictionary *request = CFBridgingRelease(skyroomd_recv(c, fds, &nfds));
    int in = fds[0], out = fds[1], err = fds[2];
    dispatch_async(dispatch_get_main_queue(), ^{
      SRClient *client = [[SRClient alloc] initWithSocket:c stdio:(const int[3]){ in, out, err }];
      if (request) {
        [self answer:request client:client];
      } else {
        [client finish:nil];
      }
    });
  });
}
@end
