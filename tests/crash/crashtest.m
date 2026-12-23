// crashtest: prints a line and dies the way it is told to, for the crash check (tests/checks/crash.sh).
#import <Foundation/Foundation.h>

__attribute__((noinline)) static void ReadNull(volatile int *p) {
  printf("%d\n", *p);
}
__attribute__((noinline)) static void Throw(void) {
  [NSException raise:@"CrashTestException" format:@"thrown on purpose"];
}

int main(int argc, char **argv) {
  @autoreleasepool {
    NSString *how = argc > 1 ? @(argv[1]) : @"";
    fprintf(stderr, "crashtest: about to %s\n", how.UTF8String);
    if ([how isEqualToString:@"segv"]) {
      ReadNull(NULL);
    }
    if ([how isEqualToString:@"throw"]) {
      Throw();
    }
    if ([how isEqualToString:@"kill"]) {
      kill(getpid(), SIGKILL);
    }
    if ([how isEqualToString:@"sleep"]) {
      sleep(60);
    }
    return 3;
  }
}
