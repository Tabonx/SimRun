#import "peer.h"
#import "xctest.h"
#include <sys/socket.h>
#include <unistd.h>

@implementation SRPeer {
  int _fd;
  dispatch_queue_t _writing, _handling;
  NSMutableDictionary<NSNumber *, SRReply> *_waiting;   // by message number; nil once the other end is gone
  unsigned long long _last;
  void (^_handler)(NSDictionary *, SRReply);
}

static BOOL ReadAll(int fd, void *p, size_t n) {
  while (n) {
    ssize_t r = read(fd, p, n);
    if (r <= 0) {
      return NO;
    }
    p = (char *)p + r;
    n -= r;
  }
  return YES;
}
static void WriteAll(int fd, const void *p, size_t n) {
  while (n) {
    ssize_t w = write(fd, p, n);
    if (w <= 0) {
      return;   // the reading thread finds out
    }
    p = (const char *)p + w;
    n -= w;
  }
}

- (instancetype)initWithSocket:(int)fd handler:(void (^)(NSDictionary *, SRReply))handler closed:(dispatch_block_t)closed {
  if ((self = [super init])) {
    _fd = fd;
    _handler = handler;
    _waiting = [NSMutableDictionary dictionary];
    _writing = dispatch_queue_create("com.tabonx.skyroom.xctest.write", DISPATCH_QUEUE_SERIAL);
    _handling = dispatch_queue_create("com.tabonx.skyroom.xctest.handle", DISPATCH_QUEUE_CONCURRENT);
    int on = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    [NSThread detachNewThreadWithBlock:^{
      [self read];
      [self close];
      dispatch_barrier_async(self->_handling, closed);
    }];
  }
  return self;
}

- (void)write:(NSDictionary *)message {
  NSError *error = nil;
  NSData *data = [NSKeyedArchiver archivedDataWithRootObject:message requiringSecureCoding:NO error:&error];
  if (!data) {
    LOG("can't send %s: %s", [message description].UTF8String, error.description.UTF8String);
    return;
  }
  dispatch_async(_writing, ^{
    uint32_t length = (uint32_t)data.length;
    WriteAll(self->_fd, &length, sizeof length);
    WriteAll(self->_fd, data.bytes, length);
  });
}

- (void)flush {
  dispatch_sync(_writing, ^{});
}

- (void)read {
  uint32_t length;
  while (ReadAll(_fd, &length, sizeof length)) {
    @autoreleasepool {
      NSMutableData *data = [NSMutableData dataWithLength:length];
      if (!ReadAll(_fd, data.mutableBytes, length)) {
        return;
      }
      NSKeyedUnarchiver *u = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:nil];
      u.requiresSecureCoding = NO;
      NSDictionary *message = [u decodeObjectForKey:NSKeyedArchiveRootObjectKey];
      NSNumber *number = message[@"number"], *answers = message[@"answers"];
      if (answers) {
        SRReply reply;
        @synchronized(self) {
          reply = _waiting[answers];
          [_waiting removeObjectForKey:answers];
        }
        if (reply) {
          dispatch_async(_handling, ^{
            reply(message[@"body"]);
          });
        }
      } else {
        dispatch_async(_handling, ^{
          self->_handler(message[@"body"], ^(NSDictionary *answer) {
            [self write:@{ @"answers": number, @"body": answer ?: @{} }];
          });
        });
      }
    }
  }
}

static NSDictionary *Gone(void) {
  return @{ @"error": [NSError errorWithDomain:@"SkyRoom" code:1 userInfo:@{ NSLocalizedDescriptionKey: @"the app isn't running" }] };
}

- (void)close {
  NSArray *replies;
  @synchronized(self) {
    replies = _waiting.allValues;
    _waiting = nil;
  }
  for (SRReply reply in replies) {
    reply(Gone());
  }
}

- (void)send:(NSDictionary *)request reply:(SRReply)reply {
  NSNumber *number;
  @synchronized(self) {
    number = @(++_last);
    _waiting[number] = reply;
    if (!_waiting) {
      number = nil;
    }
  }
  if (!number) {
    reply(Gone());
    return;
  }
  [self write:@{ @"number": number, @"body": request }];
}
@end
