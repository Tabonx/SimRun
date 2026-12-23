#include "reload.h"
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <sys/mman.h>

enum { ARENA_SIZE = 512 << 20 };   // only what is used takes memory: 50 KB for a file, 14 MB for 119 of Epoch's

static uint8_t *gArena;
static size_t gArenaSize, gArenaUsed;

// Free memory that 32-bit offsets reach from all of the app's code in [start, end).
static void *AllocateNear(uintptr_t start, uintptr_t end, size_t size) {
  vm_address_t address = end > INT32_MAX ? round_page(end - INT32_MAX) : vm_page_size, previousEnd = address;
  while (previousEnd + size < start + INT32_MAX) {
    vm_size_t regionSize = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    address = previousEnd;
    if (vm_region_64(mach_task_self(), &address, &regionSize, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object)) {
      address = start + INT32_MAX;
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
      if (SRImageTextRange((uintptr_t)header, &from, &to)) {
        start = MIN(start, from);
        end = MAX(end, to);
      }
    });
    uint8_t *arena = NULL;
    size_t arenaSize = MAX(size, ARENA_SIZE);
    while (!(arena = AllocateNear(start, end, arenaSize)) && arenaSize > size) {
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

static BOOL Reaches(uintptr_t from, uintptr_t to) {
  return llabs((int64_t)to - (int64_t)from) < (127 << 20);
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

// Room for this function's branch to a far target: the image's code signature, which the kernel reads from the file.
static uintptr_t IslandOf(uintptr_t from) {
  static NSMutableDictionary<NSNumber *, NSNumber *> *used, *islands;
  used = used ?: [NSMutableDictionary dictionary];
  islands = islands ?: [NSMutableDictionary dictionary];
  if (islands[@(from)]) {
    return islands[@(from)].unsignedLongValue;
  }
  uintptr_t start, end;
  if (!SRImageTextRange(from, &start, &end)) {
    return 0;
  }
  const struct mach_header_64 *header = (const void *)start;
  const struct load_command *command = (const void *)(header + 1);
  uintptr_t first = 0, slide = 0;
  for (uint32_t i = 0; i < header->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
    const struct segment_command_64 *segment = (const void *)command;
    if (command->cmd == LC_SEGMENT_64 && !strcmp(segment->segname, SEG_TEXT)) {
      slide = start - segment->vmaddr;
    } else if (command->cmd == LC_SEGMENT_64 && !strcmp(segment->segname, SEG_LINKEDIT)) {
      first = segment->vmaddr + slide - segment->fileoff;
      end = segment->vmaddr + slide + segment->vmsize;
    } else if (command->cmd == LC_CODE_SIGNATURE && first) {
      first += (((const struct linkedit_data_command *)command)->dataoff + 15) & ~15u;
      uintptr_t island = used[@(start)].unsignedLongValue ?: first;
      if (island + 16 > end || !Reaches(from, island)) {
        return 0;
      }
      used[@(start)] = @(island + 16);
      islands[@(from)] = @(island);
      return island;
    }
  }
  return 0;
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
