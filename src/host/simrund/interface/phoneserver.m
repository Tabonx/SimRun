// phoneserver.m — see phoneserver.h.
#import "phoneserver.h"
#import "interface.h"
#import "device/environment.h"
#import "remote/remote.h"
#include "simrund_proto.h"

static const NSTimeInterval kEvery = 15, kAfterFailure = 300;

static void Look(void) {
  static BOOL starting;
  char socket[1024], stopped[1024];
  simrund_socket_path(socket, sizeof socket);
  simrund_stopped_path(stopped, sizeof stopped);
  if (starting || ![SRDefaults() boolForKey:SRRemoteEnabledKey] || simrund_is_served(socket) || !access(stopped, F_OK)) {
    return;
  }
  starting = YES;
  SRSimrun(@[ @"remote", @"on" ], ^(NSString *problem) {
    if (problem) {
      NSLog(@"no server for the phone: %@", problem);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((problem ? kAfterFailure : 0) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      starting = NO;
    });
  });
}

void SRKeepPhoneServer(BOOL login) {
  if (![SRAppBundle() pathForResource:@"remote" ofType:@"html"]) {   // make REMOTE=0
    return;
  }
  if (login) {
    char stopped[1024];
    simrund_stopped_path(stopped, sizeof stopped);
    unlink(stopped);
  }
  Look();
  [NSTimer scheduledTimerWithTimeInterval:kEvery repeats:YES block:^(NSTimer *t) {
    Look();
  }].tolerance = kEvery / 3;
}
