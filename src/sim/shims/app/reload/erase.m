// SwiftUI builds its graph for a view from the type of its `body`, and that type spells out everything in it: add a
// `.padding()` and it is another type, which the graph in memory can't take. So in an app started for reloading, every
// view, modifier and style of the app has the body type AnyView, whatever the source says: its conformance to the
// protocol says so, and its `body` is wrapped on the way out. The compiler does the same for `some View` with
// -enable-experimental-feature OpaqueTypeErasure, which Xcode leaves off.
#include "reload.h"
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>

#define SWIFTCALL __attribute__((swiftcall))
#define CONTEXT __attribute__((swift_context))
#define INDIRECT_RESULT __attribute__((swift_indirect_result))

typedef struct {
  const void *protocolBase, *bodyType, *bodyView;   // requirements
  size_t bodyIndex;                                 // of `body` in the witness table
} SRProtocol;

typedef struct {
  uintptr_t conformance;   // the app's, which now says AnyView
  uintptr_t original;      // what the source says: a copy, then that of the last reload
  SRProtocol protocol;
} SRErased;

static SRErased *gErased;
static size_t gErasedCount;
static int32_t *gIndex;
static size_t gIndexMask;

static const void *gAnyViewConformance, *gAnyViewType;
static const void *(*swiftGetWitnessTable)(const void *conformance, const void *type, const void *arguments);
typedef struct {
  const void *type;
  size_t state;
} SRMetadataResponse;
static SWIFTCALL SRMetadataResponse (*swiftGetAssociatedType)(size_t request, const void *table, const void *type, const void *base, const void *requirement);
static SWIFTCALL const void *(*swiftGetAssociatedConformance)(const void *table, const void *type, const void *associated, const void *base, const void *requirement);
static SWIFTCALL void *(*anyViewInit)(void *view, const void *type, const void *table);

static uintptr_t Relative(uintptr_t at) {
  return at + *(const int32_t *)at;
}
static uintptr_t RelativeIndirectable(uintptr_t at) {
  uintptr_t target = Relative(at);
  return target & 1 ? *(const uintptr_t *)(target & ~(uintptr_t)1) : target;
}

static size_t Slot(uintptr_t conformance) {
  return ((conformance >> 2) * 0x9e3779b97f4a7c15 >> 20) & gIndexMask;
}

static SRErased *Find(uintptr_t conformance) {
  for (size_t i = gIndex ? Slot(conformance) : 0; gIndex && gIndex[i] >= 0; i = (i + 1) & gIndexMask) {
    if (gErased[gIndex[i]].conformance == conformance) {
      return &gErased[gIndex[i]];
    }
  }
  return NULL;
}

BOOL SREraseCovers(uintptr_t conformance) {
  return Find(conformance) != NULL;
}

BOOL SREraseUpdate(uintptr_t conformance, uintptr_t replacement) {
  SRErased *erased = Find(conformance);
  if (erased) {
    erased->original = replacement;
  }
  return erased != NULL;
}

typedef SWIFTCALL void (*SRBodyGetter)(INDIRECT_RESULT void *result, const void *type, const void *table, CONTEXT void *view);
typedef SWIFTCALL void (*SRBodyFunction)(INDIRECT_RESULT void *result, const void *argument, const void *type, const void *table, CONTEXT void *view);

static void *Erase(const void *type, const void *const *table, void (^body)(void *result, const void *const *table, size_t index)) {
  const SRErased *erased = Find((uintptr_t)table[0]);
  const SRProtocol *protocol = &erased->protocol;
  const void *const *original = swiftGetWitnessTable((const void *)erased->original, type, NULL);
  const void *bodyType = swiftGetAssociatedType(0, original, type, protocol->protocolBase, protocol->bodyType).type;
  const void *bodyView = swiftGetAssociatedConformance(original, type, bodyType, protocol->protocolBase, protocol->bodyView);
  const size_t *witnesses = ((const size_t *const *)bodyType)[-1];
  size_t size = witnesses[8], alignment = (witnesses[10] & 0xff) + 1;
  void *value = NULL;
  if (posix_memalign(&value, MAX(alignment, 16), MAX(size, 1))) {
    abort();
  }
  body(value, original, protocol->bodyIndex);
  void *result = anyViewInit(value, bodyType, bodyView);   // takes the value over
  free(value);
  return result;
}

static SWIFTCALL void ErasedGetter(INDIRECT_RESULT void *result, const void *type, const void *const *table, CONTEXT void *view) {
  *(void **)result = Erase(type, table, ^(void *value, const void *const *original, size_t index) {
    ((SRBodyGetter)original[index])(value, type, original, view);
  });
}

static SWIFTCALL void ErasedFunction(INDIRECT_RESULT void *result, const void *argument, const void *type, const void *const *table, CONTEXT void *view) {
  *(void **)result = Erase(type, table, ^(void *value, const void *const *original, size_t index) {
    ((SRBodyFunction)original[index])(value, argument, type, original, view);
  });
}

static SWIFTCALL const void *AnyViewTable(const void *associated, const void *type, const void *table) {
  return swiftGetWitnessTable(gAnyViewConformance, gAnyViewType, NULL);
}

// The parts of a protocol whose conformances have a View for a body: View, ViewModifier and the styles.
static BOOL ReadProtocol(uintptr_t protocol, SRProtocol *out, BOOL *takesArgument) {
  Dl_info info;
  if (!dladdr((const void *)protocol, &info) || info.dli_saddr != (void *)protocol || strncmp(info.dli_sname, "$s7SwiftUI", 10)) {
    return NO;
  }
  char name[256];
  snprintf(name, sizeof name, "%s", info.dli_sname);
  size_t n = strlen(name);
  if (n < 3 || strcmp(name + n - 2, "Mp")) {
    return NO;
  }
  BOOL style = SRSymbolIs(name, "StyleMp"), view = !strcmp(name, "$s7SwiftUI4ViewMp"), modifier = !strcmp(name, "$s7SwiftUI12ViewModifierMp");
  if (!style && !view && !modifier) {
    return NO;
  }
  strcpy(name + n - 2, "TL");
  out->protocolBase = dlsym(RTLD_DEFAULT, name);
  char wanted[256];
  snprintf(wanted, sizeof wanted, "%.*sP", (int)n - 2, name);
  uint32_t count = *(const uint32_t *)(protocol + 16);
  *takesArgument = !view;
  if (!out->protocolBase) {
    return NO;
  }
  for (uint32_t i = 1; i <= count; i++) {
    const void *requirement = (const char *)out->protocolBase + 8 * i;
    if (!dladdr(requirement, &info) || info.dli_saddr != requirement) {
      continue;
    }
    const char *symbol = info.dli_sname;
    if (!strncmp(symbol, "$s4Body7SwiftUI", 15) && SRSymbolIs(symbol, "PTl")) {
      out->bodyType = requirement;
    } else if (!strncmp(symbol, wanted, strlen(wanted))) {
      const char *rest = symbol + strlen(wanted);
      if (!strncmp(rest, "4Body", 5) && SRSymbolIs(symbol, "Tn")) {
        out->bodyView = requirement;
      } else if (!strcmp(rest, "4body4BodyQzvgTq") || (!strncmp(rest, "4body7content", 13) && SRSymbolIs(rest, "FTq")) ||
                 (!strncmp(rest, "8makeBody13configuration", 24) && SRSymbolIs(rest, "FTq"))) {
        out->bodyIndex = i;
      }
    }
  }
  return out->bodyType && out->bodyView && out->bodyIndex;
}

static void CopyRelative(uintptr_t to, uintptr_t from) {
  int32_t offset = *(const int32_t *)from;
  if (offset) {
    offset += (int32_t)(from - to);
  }
  *(int32_t *)to = offset;
}

void SREraseBodies(void) {
  gAnyViewConformance = dlsym(RTLD_DEFAULT, "$s7SwiftUI7AnyViewVAA0D0AAMc");
  gAnyViewType = dlsym(RTLD_DEFAULT, "$s7SwiftUI7AnyViewVN");
  swiftGetWitnessTable = dlsym(RTLD_DEFAULT, "swift_getWitnessTable");
  *(void **)&swiftGetAssociatedType = dlsym(RTLD_DEFAULT, "swift_getAssociatedTypeWitness");
  *(void **)&swiftGetAssociatedConformance = dlsym(RTLD_DEFAULT, "swift_getAssociatedConformanceWitness");
  *(void **)&anyViewInit = dlsym(RTLD_DEFAULT, "$s7SwiftUI7AnyViewVyACxcAA0D0RzlufC");
  if (!gAnyViewConformance || !gAnyViewType || !swiftGetWitnessTable || !swiftGetAssociatedType || !swiftGetAssociatedConformance || !anyViewInit) {
    return;
  }

  // the conformances to change
  NSMutableData *found = [NSMutableData data];
  __block size_t copySize = 0;
  NSMutableDictionary<NSNumber *, NSData *> *protocols = [NSMutableDictionary dictionary];
  NSMutableIndexSet *withArgument = [NSMutableIndexSet indexSet];
  SRAppImages(^(const struct mach_header_64 *header, intptr_t slide, const char *path) {
    unsigned long size = 0;
    const int32_t *records = (const int32_t *)getsectiondata(header, "__TEXT", "__swift5_proto", &size);
    if (!records) {
      return;
    }
    for (unsigned long i = 0; i < size / 4; i++) {
      uintptr_t conformance = RelativeIndirectable((uintptr_t)&records[i]);
      uint32_t flags = *(const uint32_t *)(conformance + 12);
      uint32_t conditions = (flags >> 8) & 0xff;
      // a conformance with conditions needs their witness tables to be instantiated, which its callers don't pass on
      if (!(flags & (1 << 16)) || !(flags & (1 << 17)) || conditions || (flags >> 24)) {
        continue;
      }
      uintptr_t protocol = RelativeIndirectable(conformance);
      NSData *known = protocols[@(protocol)];
      if (!known) {
        SRProtocol parts = {0};
        BOOL takesArgument = NO;
        known = ReadProtocol(protocol, &parts, &takesArgument) ? [NSData dataWithBytes:&parts length:sizeof parts] : [NSData data];
        protocols[@(protocol)] = known;
        if (takesArgument) {
          [withArgument addIndex:protocol];
        }
      }
      if (known.length) {
        SRErased erased = {.conformance = conformance};
        memcpy(&erased.protocol, known.bytes, sizeof erased.protocol);
        [found appendBytes:&erased length:sizeof erased];
        copySize += 16 + 4 + 4 + 8 * *(const uint32_t *)(conformance + 16 + ((flags >> 6) & 1) * 4) + 16;
      }
    }
  });
  gErasedCount = found.length / sizeof(SRErased);
  if (!gErasedCount) {
    return;
  }
  size_t namesSize = 64;
  uint8_t *memory = SRAllocate(namesSize + copySize + gErasedCount * 16 * sizeof(void *));
  if (!memory) {
    gErasedCount = 0;
    return;
  }
  gErased = malloc(found.length);
  memcpy(gErased, found.bytes, found.length);
  size_t slots = 16;
  while (slots < gErasedCount * 2) {
    slots *= 2;
  }
  gIndexMask = slots - 1;
  gIndex = malloc(slots * sizeof *gIndex);
  memset(gIndex, 0xff, slots * sizeof *gIndex);

  // AnyView's mangled name, and a reference to the function that gives AnyView's conformance to View
  uint8_t *typeName = memory, *viewName = memory + 32;
  strcpy((char *)typeName, "7SwiftUI7AnyViewV");
  viewName[0] = 0xff;
  viewName[1] = 7;
  int32_t accessor = (int32_t)((uintptr_t)AnyViewTable - (uintptr_t)(viewName + 2));
  memcpy(viewName + 2, &accessor, sizeof accessor);

  uintptr_t cache = (uintptr_t)memory + namesSize, copy = cache + gErasedCount * 16 * sizeof(void *);
  SRPatch *patch = [[SRPatch alloc] init];
  for (size_t i = 0; i < gErasedCount; i++) {
    SRErased *erased = &gErased[i];
    uintptr_t from = erased->conformance;
    uint32_t flags = *(const uint32_t *)(from + 12);
    size_t offset = 16 + ((flags >> 6) & 1) * 4;
    uint32_t count = *(const uint32_t *)(from + offset);
    copy = (copy + 3) & ~(uintptr_t)3;
    erased->original = copy;
    memcpy((void *)copy, (const void *)from, offset + 4 + 8 * count + 16);
    CopyRelative(copy, from);
    CopyRelative(copy + 4, from + 4);
    CopyRelative(copy + 8, from + 8);
    if (offset > 16) {
      CopyRelative(copy + 16, from + 16);
    }
    uintptr_t protocol = RelativeIndirectable(from);
    for (uint32_t w = 0; w < count; w++) {
      size_t at = offset + 4 + 8 * w;
      CopyRelative(copy + at, from + at);
      CopyRelative(copy + at + 4, from + at + 4);
      const void *requirement = (const void *)RelativeIndirectable(from + at);
      uintptr_t witness = 0;
      if (requirement == erased->protocol.bodyType) {
        witness = (uintptr_t)typeName | 1;
      } else if (requirement == erased->protocol.bodyView) {
        witness = (uintptr_t)viewName | 1;
      } else if (requirement == (const char *)erased->protocol.protocolBase + 8 * erased->protocol.bodyIndex) {
        witness = [withArgument containsIndex:protocol] ? (uintptr_t)ErasedFunction : (uintptr_t)ErasedGetter;
      }
      if (witness) {
        int32_t relative = (int32_t)(witness - (from + at + 4));
        [patch write:&relative length:sizeof relative at:from + at + 4];
      }
    }
    size_t table = offset + 4 + 8 * count;   // sizes, then its instantiator and where its instances are kept
    CopyRelative(copy + table + 4, from + table + 4);
    *(int32_t *)(copy + table + 8) = (int32_t)(cache - (copy + table + 8));
    cache += 16 * sizeof(void *);
    copy += table + 12;
    size_t slot = Slot(from);
    while (gIndex[slot] >= 0) {
      slot = (slot + 1) & gIndexMask;
    }
    gIndex[slot] = (int32_t)i;
  }
  if (![patch apply]) {
    NSLog(@"[reload] cannot change the views' conformances");
  }
}
