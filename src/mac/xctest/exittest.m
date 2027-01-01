// exittest.m: exit tests (docs/xctest.md), which XCTest refuses in any sandbox but the App Sandbox.
#import "../mac.h"
#include <dlfcn.h>
#include <sandbox.h>

extern int sandbox_check(pid_t process, const char *operation, int filter, ...);

static BOOL IsXCTest(const void *caller) {
  Dl_info info;
  return dladdr(caller, &info) && strstr(info.dli_fname, "/libXCTestSwiftSupport.dylib");
}
static int Check(pid_t process, const char *operation, int filter, ...) {
  va_list list;
  va_start(list, filter);
  void *first = va_arg(list, void *), *second = va_arg(list, void *);
  va_end(list);
  return !operation && IsXCTest(__builtin_return_address(0)) ? 0 : sandbox_check(process, operation, filter, first, second);
}
SR_INTERPOSE(Check, sandbox_check)

// The process of an exit test that hangs ends with that of the tests.
__attribute__((constructor)) static void SRExitTestStart(void) {
  if (!getenv("SWT_EXIT_TEST_ID")) {
    return;
  }
  static dispatch_source_t ends;
  pid_t tests = getppid();
  ends = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, tests, DISPATCH_PROC_EXIT, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
  dispatch_source_set_event_handler(ends, ^{
    _exit(1);
  });
  dispatch_resume(ends);
  if (tests == 1 || getppid() != tests) {
    _exit(1);
  }
}
