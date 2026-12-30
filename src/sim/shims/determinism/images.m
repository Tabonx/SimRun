// images.m — which image an address is in (internal.h).
#import "internal.h"
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <limits.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <string.h>

static const char *const kOutside[] = {
  "/CFNetwork", "/Network", "/libboringssl.dylib", "/Security", "/libcorecrypto.dylib", "/libcommonCrypto.dylib",
  "/libquic.dylib", "/libusrtcp.dylib", "/libnetwork.dylib", "/SystemConfiguration", "/libsystem_dnssd.dylib",
  "/libsystem_configuration.dylib", "/libsystem_networkextension.dylib", "/libsystem_info.dylib", "/libsystem_trace.dylib",
  "/libsystem_malloc.dylib", "/libsystem_notify.dylib", "/libsystem_containermanager.dylib", "/libdispatch.dylib",
  "/libxpc.dylib", "/Metal", "/MTLSimDriver", "/MTLSimImplementation", "/CoreAudio", "/AudioToolbox", "/libAudioToolboxUtility.dylib",
  "/AudioToolboxCore", "/AudioSession", "/AVFAudio", "/libEmbeddedSystemAUs.dylib", "/caulk", "/xpcservices.dylib",
};

typedef struct {
  uintptr_t start, end;
  SRImageKind kind;
} Range;
typedef struct {
  int count;
  Range ranges[];   // by address
} Ranges;
// Read without a lock, by functions called thousands of times a second: an image makes a new table, and the old one,
// which may be in use, is never freed (there are some dozens of them).
static Ranges *_Atomic gRanges;
static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static char gAppDir[2][PATH_MAX];   // as dyld may name it: as launched, and with symbolic links resolved

extern const char *dyld_image_path_containing_address(const void *address);

static SRImageKind KindOf(const char *path) {
  for (int i = 0; i < 2; i++) {
    if (gAppDir[i][0] && !strncmp(path, gAppDir[i], strlen(gAppDir[i]))) {
      return SRImageApp;
    }
  }
  const char *name = strrchr(path, '/');
  if (name && !strcmp(name, "/JavaScriptCore")) {
    return SRImageScripts;
  }
  if (name && !strcmp(name, "/app.dylib")) {
    return SRImageSkyRoom;
  }
  for (size_t i = 0; name && i < sizeof kOutside / sizeof *kOutside; i++) {
    if (!strcmp(name, kOutside[i])) {
      return SRImageOutside;
    }
  }
  return SRImageOther;
}

static void Added(const struct mach_header *mh, intptr_t slide) {
  const char *path = dyld_image_path_containing_address(mh);
  SRImageKind kind = path ? KindOf(path) : SRImageOther;
  if (kind == SRImageOther) {
    return;
  }
  unsigned long size = 0;
  uint8_t *text = getsegmentdata((const struct mach_header_64 *)mh, "__TEXT", &size);
  if (!text) {
    return;
  }
  os_unfair_lock_lock(&gLock);
  Ranges *old = atomic_load(&gRanges);
  int n = old ? old->count : 0, at = 0;
  Ranges *new = malloc(sizeof *new + (n + 1) * sizeof(Range));
  new->count = n + 1;
  while (at < n && old->ranges[at].start < (uintptr_t)text) {
    new->ranges[at] = old->ranges[at];
    at++;
  }
  new->ranges[at] = (Range){ (uintptr_t)text, (uintptr_t)text + size, kind };
  for (int i = at; i < n; i++) {
    new->ranges[i + 1] = old->ranges[i];
  }
  atomic_store(&gRanges, new);
  os_unfair_lock_unlock(&gLock);
}

SRImageKind SRImageOf(const void *address) {
  uintptr_t a = (uintptr_t)address;
  const Ranges *table = atomic_load_explicit(&gRanges, memory_order_acquire);
  const Range *r = table ? table->ranges : NULL;
  int lo = 0, hi = table ? table->count - 1 : -1;
  while (lo <= hi) {
    int mid = (lo + hi) / 2;
    if (a < r[mid].start) {
      hi = mid - 1;
    } else if (a >= r[mid].end) {
      lo = mid + 1;
    } else {
      return r[mid].kind;
    }
  }
  return SRImageOther;
}

void SRImagesStart(void) {
  uint32_t size = sizeof gAppDir[0];
  if (_NSGetExecutablePath(gAppDir[0], &size) == 0 && realpath(gAppDir[0], gAppDir[1])) {
    for (int i = 0; i < 2; i++) {
      *(strrchr(gAppDir[i], '/') + 1) = 0;
    }
  }
  _dyld_register_func_for_add_image(Added);
}
