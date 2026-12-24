// conformances — the index of the app's Swift protocol conformances that a device's dyld has and dyld_sim doesn't, behind
// dyld's functions for it (docs/launch.md#swift-conformances).
#import "app.h"
#import <objc/runtime.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <os/lock.h>
#include <stdatomic.h>

// mach-o/dyld_priv.h
typedef struct {
  uintptr_t kind;
  const void *value;
} Result;
enum { kFoundDescriptor = 0, kNotFound = 2 };
extern const void *_dyld_get_shared_cache_range(size_t *length);
extern bool dyld_shared_cache_some_image_overridden(void);
extern bool _dyld_has_preoptimized_swift_protocol_conformances(const struct mach_header *mh);
extern Result _dyld_find_protocol_conformance_on_disk(const void *protocol, const void *metadata, const void *descriptor, uint32_t flags);
extern Result _dyld_find_foreign_type_protocol_conformance_on_disk(const void *protocol, const char *name, size_t length, uint32_t flags);

// ---------------------------------------------------------------- what the compiler wrote (Swift's ABI/Metadata.h)
typedef struct {
  int32_t protocol, type, witnesses;
  uint32_t flags;
} Conformance;
enum { kTypeDescriptor, kIndirectTypeDescriptor, kObjCClassName, kIndirectObjCClass };   // flags >> 3 & 7: what `type` is
enum { kSynthesized = 0x80 };   // for a type imported from C, by the compiler: the same in each library that uses it
enum { kIsUnique = 0x40, kForeign = 0x20000, kMetadataMask = 0x30000, kHasImportInfo = 0x40000 };   // a type's flags

typedef struct {
  const void *protocol, *type;   // a descriptor or an Objective-C class; kNamed for a class that is given by its name
  const char *name;              // a type imported from C has one in each library that uses it, and is known by its name
  size_t length;
} Key;
static const char kNamed[] = "class";

static const void *Relative(const int32_t *at) {
  return *at ? (const char *)at + *at : NULL;
}
static const void *RelativeOrIndirect(const int32_t *at) {
  const char *to = *at ? (const char *)at + (*at & ~1) : NULL;
  return to && *at & 1 ? *(const void *const *)to : to;
}

// The name with what tells apart C types of one name: each part ends in NUL and starts with a letter for its kind.
static void NameForeignType(Key *key) {
  const int32_t *type = key->type;
  const char *start = Relative(type + 2), *end = start + strlen(start);
  if (*(const uint32_t *)type & kHasImportInfo) {
    for (const char *part = end + 1; *part; part += strlen(part) + 1) {
      if (*part == 'N') {
        start = part + 1;
      }
      if (*part == 'N' || *part == 'S' || *part == 'R') {
        end = part + strlen(part);
      }
    }
  }
  key->name = start;
  key->length = end - start;
}

typedef enum { kSkip, kIndex, kUnknown } Reading;
static Reading Read(const Conformance *c, Key *key) {
  *key = (Key){ .protocol = RelativeOrIndirect(&c->protocol) };
  uint32_t kind = c->flags >> 3 & 7;
  if (kind == kTypeDescriptor) {
    key->type = Relative(&c->type);
  } else if (kind == kIndirectTypeDescriptor || kind == kIndirectObjCClass) {
    key->type = c->type ? *(const void *const *)((const char *)&c->type + c->type) : NULL;
  } else if (kind == kObjCClassName) {
    *key = (Key){ key->protocol, kNamed, Relative(&c->type), strlen(Relative(&c->type)) };
  } else {
    return kUnknown;
  }
  if (!key->protocol || !key->type) {   // weakly linked and not on this iOS
    return kSkip;
  }
  if (kind < kObjCClassName) {
    uint32_t flags = *(const uint32_t *)key->type;
    bool isType = (flags & 0x1f) >= 16;
    if (isType && (flags & kMetadataMask) == kForeign) {
      NameForeignType(key);
    } else if (!(flags & kIsUnique)) {
      return kUnknown;
    }
  }
  return kIndex;
}

// ---------------------------------------------------------------- the table
// Entries are only ever added, at the front of their bucket, so looking up takes no lock.
typedef struct Entry {
  struct Entry *next;
  const Conformance *conformance;
} Entry;
enum { kBuckets = 4096 };
static _Atomic(Entry *) gBuckets[kBuckets];

static uint32_t Bucket(const Key *key) {
  uint64_t h = (uintptr_t)key->type;
  if (key->name && key->type != kNamed) {   // all named classes of a protocol are in one bucket, see FindClass
    h = 0;
    for (size_t i = 0; i < key->length; i++) {
      h = h * 31 + (uint8_t)key->name[i];
    }
  }
  return (h * 0x9e3779b97f4a7c15 ^ (uintptr_t)key->protocol * 0xc2b2ae3d27d4eb4f) >> 52;
}

static const Conformance *Find(const Key *key) {
  for (const Entry *e = atomic_load_explicit(&gBuckets[Bucket(key)], memory_order_acquire); e; e = e->next) {
    Key k;
    Read(e->conformance, &k);
    if (k.protocol == key->protocol &&
        (key->name ? k.name && (k.type == kNamed) == (key->type == kNamed) && k.length == key->length && !memcmp(k.name, key->name, k.length) : !k.name && k.type == key->type)) {
      return e->conformance;
    }
  }
  return NULL;
}

static const Conformance *FindClass(const void *protocol, const void *class) {
  const Conformance *c = Find(&(Key){ .protocol = protocol, .type = class });
  const Entry *e = c ? NULL : atomic_load_explicit(&gBuckets[Bucket(&(Key){ .protocol = protocol, .type = kNamed })], memory_order_acquire);
  for (; e && !c; e = e->next) {
    Key k;
    Read(e->conformance, &k);
    c = k.type == kNamed && k.protocol == protocol && (__bridge const void *)objc_lookUpClass(k.name) == class ? e->conformance : NULL;
  }
  return c;
}

// The runtime asks this once for each library, and goes through the conformances of those it is told NO about. So a library
// stays with it that has a conformance this doesn't understand, or one that another library has too: which of the two
// counts is the runtime's to say. It asks for no conformance in a process without a shared cache.
static bool HasIndex(const struct mach_header *mh) {
  unsigned long size = 0;
  const int32_t *records = mh->flags & MH_DYLIB_IN_CACHE || !_dyld_get_shared_cache_range(&size) || getenv("CONFORMANCES_DISABLE")
                               ? NULL : (const void *)getsectiondata((const struct mach_header_64 *)mh, "__TEXT", "__swift5_proto", &size);
  if (!records) {
    return _dyld_has_preoptimized_swift_protocol_conformances(mh);
  }
  size_t count = size / sizeof *records, used = 0;
  Entry *entries = malloc(count * sizeof *entries);
  uint32_t *buckets = malloc(count * sizeof *buckets);
  static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
  os_unfair_lock_lock(&lock);
  bool all = true;
  for (size_t i = 0; i < count && all; i++) {
    const Conformance *c = RelativeOrIndirect(records + i);
    Key key;
    Reading reading = Read(c, &key);
    const Conformance *same = reading == kIndex ? Find(&key) : NULL;
    all = reading != kUnknown && (!same || (c->flags & same->flags & kSynthesized));
    if (reading == kIndex && !same) {
      buckets[used] = Bucket(&key);
      entries[used++].conformance = c;
    }
  }
  for (size_t i = 0; i < used && all; i++) {
    entries[i].next = atomic_load_explicit(&gBuckets[buckets[i]], memory_order_relaxed);
    atomic_store_explicit(&gBuckets[buckets[i]], &entries[i], memory_order_release);
  }
  os_unfair_lock_unlock(&lock);
  free(buckets);
  if (!all) {
    free(entries);
  }
  return all;
}

// Since the Mac's libsystem_kernel, _platform and _pthread take the place of the cached ones in every Simulator process,
// dyld says that images of the shared cache are overridden. The runtime then goes through all of the cache's conformances
// too, as its table may name those of a library that isn't there. That matters only for a library with conformances.
static bool SomeImageOverridden(void) {
  static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
  static uint32_t seen;
  static bool overridden;
  os_unfair_lock_lock(&lock);
  for (uint32_t n = _dyld_image_count(); seen < n; seen++) {
    const struct mach_header_64 *mh = (const void *)_dyld_get_image_header(seen);
    unsigned long size;
    if (mh && !(mh->flags & MH_DYLIB_IN_CACHE) && getsectiondata(mh, "__TEXT", "__swift5_proto", &size)) {
      const struct load_command *c = (const void *)(mh + 1);
      for (uint32_t i = 0; i < mh->ncmds; i++, c = (const void *)((const char *)c + c->cmdsize)) {
        overridden |= c->cmd == LC_ID_DYLIB &&
                      _dyld_shared_cache_contains_path((const char *)c + ((const struct dylib_command *)c)->dylib.name.offset);
      }
    }
  }
  bool any = overridden;
  os_unfair_lock_unlock(&lock);
  return (any || getenv("CONFORMANCES_DISABLE")) && dyld_shared_cache_some_image_overridden();
}

static Result Answer(const Conformance *c) {
  return c ? (Result){ kFoundDescriptor, c } : (Result){ kNotFound, NULL };
}
static Result FindForType(const void *protocol, const void *metadata, const void *descriptor, uint32_t flags) {
  const Conformance *c = descriptor ? Find(&(Key){ .protocol = protocol, .type = descriptor }) : NULL;
  return Answer(c ?: metadata ? FindClass(protocol, metadata) : NULL);
}
static Result FindForForeignType(const void *protocol, const char *name, size_t length, uint32_t flags) {
  return Answer(Find(&(Key){ .protocol = protocol, .name = name, .length = length }));
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *n, *o;
} interposers[] = {
  { (const void *)SomeImageOverridden, (const void *)dyld_shared_cache_some_image_overridden },
  { (const void *)HasIndex, (const void *)_dyld_has_preoptimized_swift_protocol_conformances },
  { (const void *)FindForType, (const void *)_dyld_find_protocol_conformance_on_disk },
  { (const void *)FindForForeignType, (const void *)_dyld_find_foreign_type_protocol_conformance_on_disk },
};
