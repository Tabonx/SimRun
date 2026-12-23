// filetest: what a confined app can reach, for the isolation check (tests/checks/isolation.sh). FILES is a list of
// <read|write|list|kill>=<path or pid>, separated by |; each is tried and answered with "<what> ok" or "<what> <error>".
#import <Foundation/Foundation.h>
#include <dirent.h>
#include <fcntl.h>
#include <signal.h>

static int Try(NSString *how, const char *what) {
  if ([how isEqualToString:@"kill"]) {
    return kill(atoi(what), 0);
  }
  if ([how isEqualToString:@"list"]) {
    DIR *d = opendir(what);
    return d ? closedir(d) : -1;
  }
  int fd = open(what, [how isEqualToString:@"write"] ? O_WRONLY | O_CREAT : O_RDONLY, 0600);
  return fd < 0 ? -1 : close(fd);
}

int main(void) {
  @autoreleasepool {
    for (NSString *item in [NSProcessInfo.processInfo.environment[@"FILES"] componentsSeparatedByString:@"|"]) {
      NSRange eq = [item rangeOfString:@"="];
      NSString *what = [[item substringFromIndex:NSMaxRange(eq)] stringByReplacingOccurrencesOfString:@"~" withString:NSHomeDirectory()];
      int r = Try([item substringToIndex:eq.location], what.fileSystemRepresentation);
      printf("%s %s\n", item.UTF8String, r ? strerror(errno) : "ok");
    }
  }
  return 0;
}
