// dyld.c: see dyld.h.
#include "dyld.h"
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

const struct mach_header_64 *SimDyld(const void *caller) {
  const struct mach_header_64 *h = (const void *)((uintptr_t)caller & ~(uintptr_t)0xfff);
  while (h->magic != MH_MAGIC_64 || h->filetype != MH_DYLINKER) {
    h = (const void *)((const char *)h - 0x1000);
  }
  return h;
}

void *DyldSymbol(const struct mach_header_64 *h, const char *name) {
  const struct load_command *c = (const void *)(h + 1);
  const struct segment_command_64 *text = NULL, *linkedit = NULL;
  const struct symtab_command *symtab = NULL;
  for (uint32_t i = 0; i < h->ncmds; i++, c = (const void *)((const char *)c + c->cmdsize)) {
    const struct segment_command_64 *s = (const void *)c;
    if (c->cmd == LC_SEGMENT_64 && !strcmp(s->segname, SEG_TEXT)) {
      text = s;
    } else if (c->cmd == LC_SEGMENT_64 && !strcmp(s->segname, SEG_LINKEDIT)) {
      linkedit = s;
    } else if (c->cmd == LC_SYMTAB) {
      symtab = (const void *)c;
    }
  }
  if (!text || !linkedit || !symtab) {
    return NULL;
  }
  intptr_t slide = (intptr_t)h - (intptr_t)text->vmaddr;
  const char *file = (const char *)(slide + linkedit->vmaddr - linkedit->fileoff);
  const struct nlist_64 *symbols = (const void *)(file + symtab->symoff);
  for (uint32_t i = 0; i < symtab->nsyms; i++) {
    if (!strcmp(file + symtab->stroff + symbols[i].n_un.n_strx, name)) {
      return (void *)(slide + symbols[i].n_value);
    }
  }
  return NULL;
}

// ---------------------------------------------------------------- finding a loaded library by its path
// For every library that one of the libraries being loaded links, dyld asks the loaded ones in turn whether they are it:
// Loader::matchesPath(). In a Simulator process each has two names, its path in the runtime and its install name, and
// dyld reads the second from the Mach-O header with some 400 ns of checks, every time. That is a second of CPU time for a
// big app, and another for UIKit's accessibility bundle, which brings 466 libraries. This does the same with a plain walk
// over the load commands for libraries in the shared cache, and leaves the others to dyld.
//
// The code is copied into the process whose dyld it speeds up: it has a section of its own, calls nothing and refers to
// nothing but what follows it there.
typedef bool (*matches_fn)(const char *loader, const void *state, const char *path);
typedef struct {
  matches_fn dyldMatches;
  uint64_t headerOffset, pathOffset;   // in a JustInTimeLoader: the image's address, and where its path starts
} matches_t;

#define COPIED __attribute__((section("__TEXT,__matches,regular,pure_instructions"), no_builtin, nodebug))

// Eight bytes at a time where neither string can end in front of an unmapped page: the paths have their first 200 in common.
COPIED __attribute__((always_inline)) static inline bool Same(const char *a, const char *b) {
  for (;;) {
    while (((uintptr_t)a & 0xfff) <= 0xff8 && ((uintptr_t)b & 0xfff) <= 0xff8) {
      uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
      if (x != y || ((x - 0x0101010101010101) & ~x & 0x8080808080808080)) {
        break;
      }
      a += 8;
      b += 8;
    }
    for (int i = 0; i < 8; i++, a++, b++) {
      if (*a != *b || !*a) {
        return *a == *b;
      }
    }
  }
}
COPIED __attribute__((used, noinline)) static bool Matches(const char *loader, const void *state, const char *path, const matches_t *m) {
  const struct mach_header_64 *h = *(const struct mach_header_64 *const *)(loader + m->headerOffset);
  if (!(h->flags & MH_DYLIB_IN_CACHE)) {
    return m->dyldMatches(loader, state, path);
  }
  if (Same(path, loader + *(const uint16_t *)(loader + m->pathOffset))) {
    return true;
  }
  const struct load_command *c = (const void *)(h + 1);
  for (uint32_t i = 0; i < h->ncmds; i++, c = (const void *)((const char *)c + c->cmdsize)) {
    if (c->cmd == LC_ID_DYLIB) {
      return Same(path, (const char *)c + ((const struct dylib_command *)c)->dylib.name.offset);
    }
  }
  return false;
}
extern const char kMatches[] __asm("section$start$__TEXT$__matches"), kMatchesEnd[] __asm("section$end$__TEXT$__matches");

// `ldr x<any>, [x<base>, #offset]`
static bool IsLoad(uint32_t code, uint32_t base, uint64_t *offset) {
  *offset = (code >> 10 & 0xfff) * 8;
  return (code & 0xffc003e0) == (0xf9400000 | base << 5);
}
// Instructions a function can begin with that mean the same anywhere: sub sp, stp, add x29, mov
static bool IsMovable(uint32_t code) {
  return (code & 0xff8003ff) == 0xd10003ff || (code & 0xfe400000) == 0xa8000000 || (code & 0xff8003ff) == 0x910003fd ||
         (code & 0xffe0ffe0) == 0xaa0003e0;
}

enum { kJump = 4 };   // instructions: ldr x16, #8; br x16; the address
static void WriteJump(uint32_t *at, vm_address_t to) {
  at[0] = 0x58000050;
  at[1] = 0xd61f0200;
  memcpy(at + 2, &to, sizeof to);
}

static bool SpeedUp(mach_port_t task, vm_address_t dyld, const struct mach_header_64 *same) {
  const uint32_t *matches = DyldSymbol(same, "__ZNK5dyld416JustInTimeLoader11matchesPathERKNS_12RuntimeStateEPKc");
  const uint32_t *header = DyldSymbol(same, "__ZNK5dyld416JustInTimeLoader2mfERKNS_12RuntimeStateE");
  matches_t m;
  if (!matches || !header || !IsLoad(header[0], 0, &m.headerOffset) || header[1] != 0xd65f03c0) {
    return false;
  }
  bool found = false;
  for (int i = 0; i < 12 && !found; i++) {   // ldr xN, [x0, #offset]; add x1, x0, wN, uxth
    found = IsLoad(matches[i], 0, &m.pathOffset) && matches[i + 1] == (0x8b202001 | (matches[i] & 31) << 16);
  }
  for (int i = 0; i < kJump; i++) {
    found = found && IsMovable(matches[i]);
  }
  size_t offset = (uintptr_t)matches & vm_page_mask, size = (size_t)(kMatchesEnd - kMatches);
  vm_address_t page = dyld + ((uintptr_t)matches - (uintptr_t)same) - offset, copy = 0;
  if (!found || offset + kJump * sizeof *matches > vm_page_size || vm_allocate(task, &copy, 2 * vm_page_size, VM_FLAGS_ANYWHERE)) {
    return false;
  }
  // The page the function is on is replaced by a changed copy: the kernel lets a process without the hardened runtime
  // run that, but not a page of a signed file that was written to. The second page: what follows, one after the other.
  struct {
    uint32_t original[2 * kJump];   // how dyld's function begins, and a jump to the rest of it
    uint32_t enter[2 + kJump];      // with where `m` is as the fourth argument, to the code
    uint32_t padding[2];
    matches_t m;
  } *more;
  char *pages = calloc(2, vm_page_size);
  memcpy(pages, (const char *)matches - offset, vm_page_size);
  more = (void *)(pages + vm_page_size);
  vm_address_t there = copy + vm_page_size;
  memcpy(more->original, matches, kJump * sizeof *matches);
  WriteJump(more->original + kJump, page + offset + kJump * sizeof *matches);
  more->enter[0] = 0x10000003 | (uint32_t)((offsetof(typeof(*more), m) - offsetof(typeof(*more), enter)) / 4) << 5;   // adr x3, m
  more->enter[1] = 0xd503201f;                                                                                       // nop
  WriteJump(more->enter + 2, there + sizeof *more + ((uintptr_t)Matches - (uintptr_t)kMatches));
  m.dyldMatches = (matches_fn)there;
  more->m = m;
  memcpy(more + 1, kMatches, size);
  WriteJump((uint32_t *)(pages + offset), there + offsetof(typeof(*more), enter));
  vm_prot_t now, most;
  bool done = sizeof *more + size <= vm_page_size && !vm_write(task, copy, (vm_offset_t)pages, (mach_msg_type_number_t)(2 * vm_page_size)) &&
              !vm_protect(task, copy, 2 * vm_page_size, 0, VM_PROT_READ | VM_PROT_EXECUTE);
  free(pages);
  if (done && task == mach_task_self()) {
    sys_icache_invalidate((void *)copy, 2 * vm_page_size);
  }
  done = done && !vm_remap(task, &page, vm_page_size, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, task, copy, 0, &now, &most, VM_INHERIT_COPY);
  if (done && task == mach_task_self()) {
    sys_icache_invalidate((void *)page, vm_page_size);
  }
  return done;
}

bool SpeedUpPathSearch(mach_port_t task, vm_address_t dyld) {
  struct {
    struct mach_header_64 h;
    char commands[0x3000];
  } start;
  vm_size_t size = 0;
  if (vm_read_overwrite(task, dyld, sizeof start, (vm_address_t)&start, &size)) {
    return false;
  }
  const struct load_command *c = (const void *)start.commands;
  size = 0;
  for (uint32_t i = 0; i < start.h.ncmds && (const char *)c < start.commands + sizeof start.commands - sizeof(struct segment_command_64); i++) {
    const struct segment_command_64 *s = (const void *)c;
    size = c->cmd == LC_SEGMENT_64 && s->vmaddr + s->vmsize > size ? s->vmaddr + s->vmsize : size;
    c = (const void *)((const char *)c + c->cmdsize);
  }
  vm_offset_t copy;
  mach_msg_type_number_t n;
  if (vm_read(task, dyld, size, &copy, &n)) {
    return false;
  }
  bool done = SpeedUp(task, dyld, (const void *)copy);
  vm_deallocate(mach_task_self(), copy, n);
  return done;
}
