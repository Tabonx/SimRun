// random.m — random numbers from a seed (RANDOM_SEED), for arc4random, SystemRandomNumberGenerator, UUID and what else asks
// the system for random bytes.
//
// One sequence for the whole process would differ from run to run, as its threads take turns in a different order. So
// every place in the code that asks has a sequence of its own: made from the seed and from where in the app's own code
// the call comes from (or, when no code of the app's is on the stack, where in the library).
// Keys and nonces of the network stack and TLS stay really random (images.m).
#import "internal.h"
#include <CommonCrypto/CommonRandom.h>
#include <Security/Security.h>
#include <dlfcn.h>
#include <os/lock.h>
#include <stdlib.h>
#include <string.h>
#include <uuid/uuid.h>

extern int getentropy(void *bytes, size_t n);   // sys/random.h is not in the iOS SDK

static bool gSeeded;
static uint64_t gSeed;

typedef struct {
  uint64_t place, state;
} Sequence;
static Sequence *gSequences;   // open addressing
static size_t gCapacity, gUsed;
static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;

static uint64_t Mix(uint64_t z) {   // splitmix64
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ull;
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebull;
  return z ^ (z >> 31);
}
static Sequence *Find(uint64_t place) {   // with gLock held
  if (2 * gUsed >= gCapacity) {
    size_t capacity = gCapacity ? 2 * gCapacity : 256;
    Sequence *old = gSequences, *new = calloc(capacity, sizeof *new);
    for (size_t i = 0; i < gCapacity; i++) {
      if (old[i].place) {
        size_t at = old[i].place % capacity;
        while (new[at].place) {
          at = (at + 1) % capacity;
        }
        new[at] = old[i];
      }
    }
    free(old);
    gSequences = new;
    gCapacity = capacity;
  }
  size_t at = place % gCapacity;
  while (gSequences[at].place && gSequences[at].place != place) {
    at = (at + 1) % gCapacity;
  }
  if (!gSequences[at].place) {
    gSequences[at] = (Sequence){ place, Mix(gSeed ^ place) };
    gUsed++;
  }
  return &gSequences[at];
}

// Where `address` is, the same in every run: its image's name and the distance into it.
static uint64_t PlaceOf(const void *address) {
  Dl_info info;
  if (!dladdr(address, &info)) {
    return 1;
  }
  uint64_t h = 14695981039346656037ull;   // FNV-1a
  const char *slash = strrchr(info.dli_fname, '/');
  for (const char *p = slash ? slash + 1 : info.dli_fname; *p; p++) {
    h = (h ^ (uint8_t)*p) * 1099511628211ull;
  }
  return Mix(h + ((uintptr_t)address - (uintptr_t)info.dli_fbase)) | 1;
}
static uint64_t Place(const void *caller, void **frame) {
  if (SRImageOf(caller) == SRImageApp) {
    return PlaceOf(caller);
  }
  void **bottom = pthread_get_stackaddr_np(pthread_self());
  for (int i = 0; i < 40 && frame && frame < bottom && !((uintptr_t)frame & 7); i++) {
    void *back = (void *)((uintptr_t)frame[1] & 0x7fffffffffull);
    if (SRImageOf(back) == SRImageApp) {
      return PlaceOf(back);
    }
    void **next = (void **)((uintptr_t)frame[0] & 0x0fffffffffffffffull);   // async frames mark theirs in the top bits
    if (next <= frame) {
      break;
    }
    frame = next;
  }
  return PlaceOf(caller);
}

static void Fill(void *bytes, size_t n, const void *caller, void **frame) {
  uint64_t place = Place(caller, frame);
  uint8_t *out = bytes;
  os_unfair_lock_lock(&gLock);
  Sequence *s = Find(place);
  while (n) {
    uint64_t r = Mix(s->state += 0x9e3779b97f4a7c15ull);
    size_t some = n < sizeof r ? n : sizeof r;
    memcpy(out, &r, some);
    out += some;
    n -= some;
  }
  os_unfair_lock_unlock(&gLock);
}
static bool IsSeeded(const void *caller) {
  return gSeeded && SRImageOf(caller) != SRImageOutside;
}
#define FILL(bytes, n) Fill(bytes, n, SR_CALLER, __builtin_frame_address(0))

static uint32_t Arc4Random(void) {
  uint32_t r;
  if (!IsSeeded(SR_CALLER)) {
    return arc4random();
  }
  FILL(&r, sizeof r);
  return r;
}
static void Arc4RandomBuf(void *bytes, size_t n) {
  if (!IsSeeded(SR_CALLER)) {
    arc4random_buf(bytes, n);
    return;
  }
  FILL(bytes, n);
}
static uint32_t Arc4RandomUniform(uint32_t bound) {
  if (!IsSeeded(SR_CALLER)) {
    return arc4random_uniform(bound);
  }
  uint64_t r;
  FILL(&r, sizeof r);
  return bound < 2 ? 0 : (uint32_t)(((__uint128_t)r * bound) >> 64);
}
static int GetEntropy(void *bytes, size_t n) {
  if (!IsSeeded(SR_CALLER) || n > 256) {
    return getentropy(bytes, n);
  }
  FILL(bytes, n);
  return 0;
}
static CCRNGStatus GenerateBytes(void *bytes, size_t n) {
  if (!IsSeeded(SR_CALLER)) {
    return CCRandomGenerateBytes(bytes, n);
  }
  FILL(bytes, n);
  return kCCSuccess;
}
static int CopyBytes(SecRandomRef rnd, size_t n, void *bytes) {
  if (!IsSeeded(SR_CALLER)) {
    return SecRandomCopyBytes(rnd, n, bytes);
  }
  FILL(bytes, n);
  return errSecSuccess;
}
static void GenerateUUID(uuid_t uuid) {
  if (!IsSeeded(SR_CALLER)) {
    uuid_generate_random(uuid);
    return;
  }
  FILL(uuid, sizeof(uuid_t));
  uuid[6] = (uuid[6] & 0x0f) | 0x40;
  uuid[8] = (uuid[8] & 0x3f) | 0x80;
}

SR_INTERPOSERS interposers[] = {
  SR_INTERPOSE(Arc4Random, arc4random),
  SR_INTERPOSE(Arc4RandomBuf, arc4random_buf),
  SR_INTERPOSE(Arc4RandomUniform, arc4random_uniform),
  SR_INTERPOSE(GetEntropy, getentropy),
  SR_INTERPOSE(GenerateBytes, CCRandomGenerateBytes),
  SR_INTERPOSE(CopyBytes, SecRandomCopyBytes),
  SR_INTERPOSE(GenerateUUID, uuid_generate_random),
  SR_INTERPOSE(GenerateUUID, uuid_generate),
};

void SRRandomStart(void) {
  const char *seed = getenv("RANDOM_SEED");
  if (!seed) {
    return;
  }
  gSeed = strtoull(seed, NULL, 0);
  gSeeded = true;
  srandom((unsigned)gSeed);
  srand48((long)gSeed);
  VLOG("random numbers from the seed %llu", gSeed);
}
