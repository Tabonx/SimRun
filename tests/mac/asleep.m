// asleep.dylib: no display is active, as while all of them sleep (tests/mac/test_asleep.py). It comes after mac.dylib, so dyld calls it
// instead of mac.dylib's function, and mac.dylib calls it instead of the system's.
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <string.h>

static CGError Active(uint32_t most, CGDirectDisplayID *displays, uint32_t *count) {
  static __thread bool nested;
  Dl_info next;
  if (!nested && dladdr(CGGetActiveDisplayList, &next) && strstr(next.dli_fname, "/mac.dylib")) {
    nested = true;
    CGError error = CGGetActiveDisplayList(most, displays, count);
    nested = false;
    return error;
  }
  if (count) {
    *count = 0;
  }
  return kCGErrorSuccess;
}
__attribute__((used, section("__DATA,__interpose"))) static const void *interpose[] = { Active, CGGetActiveDisplayList };
