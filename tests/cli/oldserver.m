// oldserver <socket>: a SimRun from before the interface. Its app runs, so it doesn't retire, and it answers `show` with nothing.
// Prints what it was asked, one JSON object per line.
#import <Foundation/Foundation.h>
#include "simrund_proto.h"

int main(int argc, char **argv) {
  @autoreleasepool {
    struct sockaddr_un a;
    int listener = socket(AF_UNIX, SOCK_STREAM, 0);
    if (argc != 2 || simrund_socket_addr(argv[1], &a) || bind(listener, (struct sockaddr *)&a, sizeof a) || listen(listener, 8)) {
      perror("oldserver");
      return 1;
    }
    puts("ready");
    for (;;) {
      fflush(stdout);
      int client = accept(listener, NULL, NULL);
      NSDictionary *asked = CFBridgingRelease(simrund_recv(client, NULL, NULL));
      if (asked) {
        puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:asked options:0 error:nil] encoding:NSUTF8StringEncoding].UTF8String);
      }
      if ([asked[@"action"] isEqual:@"retire"]) {
        simrund_send(client, (__bridge CFDictionaryRef) @{ @"error": @"SimRun is in use", @"code": @"in_use" }, NULL, 0);
      }
      close(client);
    }
  }
}
