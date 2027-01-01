// crashtest: prints a line and dies the way it is told to, for the crash check (tests/checks/crash.sh).
#import <Foundation/Foundation.h>
#include <crt_externs.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <spawn.h>
#include <xpc/xpc.h>

void xpc_connection_enable_sim2host_4sim(xpc_connection_t);
int guarded_open_np(const char *, const uint64_t *, unsigned, int, ...);

__attribute__((noinline)) static void ReadNull(volatile int *p) {
  printf("%d\n", *p);
}
__attribute__((noinline)) static void Throw(void) {
  [NSException raise:@"CrashTestException" format:@"thrown on purpose"];
}

// What .NET prints of an exception that nothing catches, and then Mono of the process.
static void AbortManaged(const char *prefix, const char *source) {
  fprintf(stderr, "%sSystem.InvalidOperationException: thrown on purpose\nin two lines\n"
                  "   at Library.Call() in /_/src/Library.cs:line 7\n   at App.Save() in %s:line 42\n", prefix, source);
  for (int i = 0; i < 40; i++) {
    fprintf(stderr, "\t0x%x - what Mono knows of the process\n", i);
  }
  abort();
}

// The kernel kills a process that closes a file that it has guarded against that.
__attribute__((noinline)) static void CloseGuarded(void) {
  uint64_t guard = 1;
  close(guarded_open_np("/dev/null", &guard, 3, O_RDONLY | O_CLOEXEC));
  puts("closed");
}

// What the Mac's Metal gets of an app that is killed while it connects: a second connection of a process whose first one
// has ended. SkyRoom's libraries would open a first one, so it is a process without them.
static void SpawnConnectLate(const char *program) {
  unsetenv("DYLD_INSERT_LIBRARIES");
  pid_t pid;
  int status = -1;
  if (!posix_spawn(&pid, program, NULL, NULL, (char *[]){ (char *)program, "connect-late-now", NULL }, *_NSGetEnviron())) {
    waitpid(pid, &status, 0);
  }
  exit(status ? 4 : 0);
}
static void ConnectLate(void) {
  xpc_connection_t (*connect_to)(const char *, dispatch_queue_t, uint64_t) = dlsym(RTLD_DEFAULT, "xpc_connection_create_mach_service");
  xpc_connection_t metal = connect_to("com.apple.metal.simulator", NULL, 0);
  xpc_connection_enable_sim2host_4sim(metal);
  xpc_connection_set_event_handler(metal, ^(xpc_object_t event) {});
  xpc_connection_resume(metal);
  xpc_object_t connect = xpc_dictionary_create(NULL, NULL, 0);
  xpc_dictionary_set_uint64(connect, "messageType", 0);
  xpc_dictionary_set_uint64(connect, "connectionType", 1);
  xpc_dictionary_set_uint64(connect, "processRef", 123456);
  xpc_connection_send_message_with_reply_sync(metal, connect);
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
    if ([how isEqualToString:@"mono"]) {
      AbortManaged("Unhandled Exception:\n", argv[0]);
    }
    if ([how isEqualToString:@"coreclr"]) {
      AbortManaged("Unhandled exception. ", argv[0]);
    }
    if ([how isEqualToString:@"guard"]) {
      CloseGuarded();
    }
    if ([how isEqualToString:@"kill"]) {
      kill(getpid(), SIGKILL);
    }
    if ([how isEqualToString:@"connect-late"]) {
      SpawnConnectLate(argv[0]);
    }
    if ([how isEqualToString:@"connect-late-now"]) {
      ConnectLate();
      return 0;
    }
    if ([how isEqualToString:@"sleep"]) {
      sleep(60);
    }
    return 3;
  }
}
