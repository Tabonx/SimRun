// oldserver <socket>: a SkyRoom from before the interface. Its app runs, so it doesn't retire.
// Prints what it was asked, one JSON object per line, before it answers.
#import <Foundation/Foundation.h>
#include "skyroomd_proto.h"

int main(int argc, char **argv) {
  @autoreleasepool {
    struct sockaddr_un a;
    int listener = socket(AF_UNIX, SOCK_STREAM, 0);
    if (argc != 2 || skyroomd_socket_addr(argv[1], &a) || bind(listener, (struct sockaddr *)&a, sizeof a) || listen(listener, 8)) {
      perror("oldserver");
      return 1;
    }
    setvbuf(stdout, NULL, _IOLBF, 0);
    puts("ready");
    for (;;) {
      int client = accept(listener, NULL, NULL);
      NSDictionary *asked = CFBridgingRelease(skyroomd_recv(client, NULL, NULL));
      if (asked) {
        puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:asked options:0 error:nil] encoding:NSUTF8StringEncoding].UTF8String);
      }
      if ([asked[@"action"] isEqual:@"retire"]) {
        skyroomd_send(client, (__bridge CFDictionaryRef) @{ @"error": @"SkyRoom is in use", @"code": @"in_use" }, NULL, 0);
      }
      close(client);
    }
  }
}
