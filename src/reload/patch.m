#include "reload.h"
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <sys/mman.h>

enum { ARENA_SIZE = 512 << 20 };   // only what is used takes memory: 50 KB for a file, 14 MB for 119

static uint8_t *gArena;
static size_t gArenaSize, gArenaUsed;

// Free memory within `reach` of all of the app's code in [start, end).
static void *AllocateNear(uintptr_t start, uintptr_t end, size_t size, size_t reach) {
  vm_address_t address = end > reach ? round_page(end - reach) : vm_page_size, previousEnd = address;
  while (previousEnd + size < start + reach) {
    vm_size_t regionSize = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    address = previousEnd;
    if (vm_region_64(mach_task_self(), &address, &regionSize, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object)) {
      address = start + reach;
      regionSize = 0;
    }
    vm_address_t found = previousEnd;   // what is below the main executable looks free, but can't be allocated
    if (address >= previousEnd + size && !vm_allocate(mach_task_self(), &found, size, VM_FLAGS_FIXED)) {
      return (void *)found;
    }
    previousEnd = MAX(previousEnd, address + regionSize);
  }
  return NULL;
}

void *SRAllocate(size_t size) {
  size = round_page(size);
  if (gArenaUsed + size > gArenaSize) {
    __block uintptr_t start = UINTPTR_MAX, end = 0;
    SRAppImages(^(const struct mach_header_64 *header, intptr_t slide, const char *path) {
      uintptr_t from, to;
      if (SRImageTextRange((uintptr_t)header, &from, &to, NULL)) {
        start = MIN(start, from);
        end = MAX(end, to);
      }
    });
    uint8_t *arena = NULL;
    size_t arenaSize = MAX(size, ARENA_SIZE);
    while (!(arena = AllocateNear(start, end, arenaSize, INT32_MAX)) && arenaSize > size) {
      arenaSize = MAX(size, round_page(arenaSize / 2));
    }
    if (!arena) {
      return NULL;
    }
    gArena = arena;
    gArenaSize = arenaSize;
    gArenaUsed = 0;
  }
  void *result = gArena + gArenaUsed;
  gArenaUsed += size;
  return result;
}

// Gives back what was allocated last.
void SRDeallocate(void *memory, size_t size) {
  size = round_page(size);
  mmap(memory, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE | MAP_FIXED, -1, 0);
  if ((uint8_t *)memory + size == gArena + gArenaUsed) {
    gArenaUsed -= size;
  }
}

static uint32_t Branch(uintptr_t from, uintptr_t to) {
  return 0x14000000 | (((to - from) / 4) & 0x3ffffff);
}

enum { REACH = 127 << 20 };   // of a branch
static BOOL Reaches(uintptr_t from, uintptr_t to) {
  return llabs((int64_t)to - (int64_t)from) < REACH;
}

// Whether a function may end before its third instruction: `return true` is two.
static BOOL IsShort(uintptr_t function) {
  const uint32_t *code = (const uint32_t *)function;
  for (int i = 0; i < 2; i++) {
    BOOL jumps = (code[i] & 0xfc000000) == 0x14000000, returns = (code[i] & 0xfffffc1f) == 0xd61f0000 || (code[i] & 0xfffffc1f) == 0xd65f0000;
    BOOL traps = (code[i] & 0xffe0001f) == 0xd4200000;
    if (jumps || returns || traps) {
      return YES;
    }
  }
  return NO;
}

// Room in the image or near it for this function's branch to a far target.
static uintptr_t IslandOf(uintptr_t from) {
  enum { SIZE = 16 };
  static NSMutableDictionary<NSNumber *, NSNumber *> *nextInside, *next, *islands;
  nextInside = nextInside ?: [NSMutableDictionary dictionary];
  next = next ?: [NSMutableDictionary dictionary];
  islands = islands ?: [NSMutableDictionary dictionary];
  if (islands[@(from)]) {
    return islands[@(from)].unsignedLongValue;
  }
  uintptr_t start, end, used;
  if (!SRImageTextRange(from, &start, &end, &used)) {
    return 0;
  }
  uintptr_t inside = nextInside[@(start)] ? nextInside[@(start)].unsignedLongValue : (used + SIZE - 1) / SIZE * SIZE;
  if (inside + SIZE <= end && Reaches(from, inside)) {
    nextInside[@(start)] = @(inside + SIZE);
    islands[@(from)] = @(inside);
    return inside;
  }
  uintptr_t island = next[@(start)].unsignedLongValue;
  if (!(island % vm_page_size)) {   // none yet, or the page is full
    island = (uintptr_t)AllocateNear(start, end, vm_page_size, REACH);
    if (!island || mprotect((void *)island, vm_page_size, PROT_READ | PROT_EXEC)) {
      return 0;
    }
  }
  next[@(start)] = @(island + SIZE);
  islands[@(from)] = @(island);
  return island;
}

typedef struct {
  uintptr_t addr;
  uint32_t length;
  uint8_t bytes[16];
} SRWrite;

@implementation SRPatch {
  NSMutableData *_writes;
}

- (instancetype)init {
  self = [super init];
  _writes = [NSMutableData data];
  return self;
}

- (void)write:(const void *)bytes length:(size_t)length at:(uintptr_t)addr {
  while (length) {
    SRWrite write = {.addr = addr, .length = (uint32_t)MIN(MIN(length, sizeof write.bytes), trunc_page(addr) + vm_page_size - addr)};
    memcpy(write.bytes, bytes, write.length);
    [_writes appendBytes:&write length:sizeof write];
    bytes = (const uint8_t *)bytes + write.length;
    addr += write.length;
    length -= write.length;
  }
}

- (BOOL)redirect:(uintptr_t)from to:(uintptr_t)to {
  uintptr_t target = to;
  if (!Reaches(from, to) && !IsShort(from)) {
    int64_t pages = (int64_t)(to >> 12) - (int64_t)(from >> 12);
    const uint32_t code[3] = {
        0x90000010 | (uint32_t)(pages & 3) << 29 | (uint32_t)((pages >> 2) & 0x7ffff) << 5,   // adrp x16, to
        0x91000210 | (uint32_t)(to & 0xfff) << 10,                                             // add x16, x16, to
        0xd61f0200,                                                                            // br x16
    };
    [self write:code length:sizeof code at:from];
    return YES;
  }
  if (!Reaches(from, to)) {
    target = IslandOf(from);
    if (!target) {
      return NO;
    }
    const uint32_t code[4] = {0x58000050, 0xd61f0200, (uint32_t)to, (uint32_t)(to >> 32)};   // ldr x16, #8; br x16; .quad to
    [self write:code length:sizeof code at:target];
  }
  uint32_t branch = Branch(from, target);
  [self write:&branch length:sizeof branch at:from];
  return YES;
}

static vm_prot_t ProtectionOf(uintptr_t page) {
  vm_address_t at = page;
  vm_size_t size = 0;
  vm_region_basic_info_data_64_t info;
  mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
  mach_port_t object = MACH_PORT_NULL;
  if (vm_region_64(mach_task_self(), &at, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object) || at > page) {
    return VM_PROT_NONE;
  }
  return info.protection;
}

// Pages that can't be written are swapped in whole: a thread running in one goes on undisturbed, and a signed image's
// code pages aren't executable again once written.
- (BOOL)apply {
  NSMutableDictionary<NSNumber *, NSNumber *> *protections = [NSMutableDictionary dictionary];
  NSMutableDictionary<NSNumber *, NSMutableData *> *copies = [NSMutableDictionary dictionary];
  const SRWrite *writes = _writes.bytes;
  size_t count = _writes.length / sizeof *writes;
  for (size_t i = 0; i < count; i++) {
    uintptr_t page = trunc_page(writes[i].addr);
    if (!protections[@(page)]) {
      vm_prot_t protection = ProtectionOf(page);
      if (!protection) {
        return NO;
      }
      protections[@(page)] = @(protection);
      if (!(protection & VM_PROT_WRITE)) {
        copies[@(page)] = [NSMutableData dataWithBytes:(const void *)page length:vm_page_size];
      }
    }
  }
  for (size_t i = 0; i < count; i++) {
    uintptr_t page = trunc_page(writes[i].addr);
    uint8_t *into = copies[@(page)] ? copies[@(page)].mutableBytes : (uint8_t *)page;
    memcpy(into + (writes[i].addr - page), writes[i].bytes, writes[i].length);
  }
  for (NSNumber *page in copies) {
    vm_address_t address = page.unsignedLongLongValue;
    void *copy = mmap(NULL, vm_page_size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (copy == MAP_FAILED) {
      return NO;
    }
    memcpy(copy, copies[page].bytes, vm_page_size);
    vm_prot_t current, maximum;
    kern_return_t result = mprotect(copy, vm_page_size, protections[page].intValue | PROT_EXEC);
    if (!result) {
      sys_icache_invalidate(copy, vm_page_size);
      result = vm_remap(mach_task_self(), &address, vm_page_size, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, mach_task_self(),
                             (vm_address_t)copy, TRUE, &current, &maximum, VM_INHERIT_COPY);
    }
    munmap(copy, vm_page_size);
    if (result) {
      return NO;
    }
    sys_icache_invalidate((void *)address, vm_page_size);
  }
  return YES;
}
@end
