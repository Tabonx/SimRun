// dyld.c: see dyld.h.
#include "dyld.h"
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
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
// dyld reads the second from the Mach-O header with some 400 ns of checks, every time. A dlopen() of UIKit's accessibility
// bundle, which brings 466 libraries, takes a second of CPU time that way. This does the same with a plain walk over the
// load commands for libraries in the shared cache, and leaves the others to dyld.
typedef bool (*matches_fn)(const char *loader, const void *state, const char *path);
static matches_fn gDyldMatches;
static uint32_t gHeaderOffset, gPathOffset;   // in a JustInTimeLoader: the image's address, and where its path starts

static bool Matches(const char *loader, const void *state, const char *path) {
  const struct mach_header_64 *h = *(const struct mach_header_64 *const *)(loader + gHeaderOffset);
  if (!(h->flags & MH_DYLIB_IN_CACHE)) {
    return gDyldMatches(loader, state, path);
  }
  if (!strcmp(path, loader + *(const uint16_t *)(loader + gPathOffset))) {
    return true;
  }
  const struct load_command *c = (const void *)(h + 1);
  for (uint32_t i = 0; i < h->ncmds; i++, c = (const void *)((const char *)c + c->cmdsize)) {
    if (c->cmd == LC_ID_DYLIB) {
      return !strcmp(path, (const char *)c + ((const struct dylib_command *)c)->dylib.name.offset);
    }
  }
  return false;
}

// `ldr x<any>, [x<base>, #offset]`
static bool IsLoad(uint32_t code, uint32_t base, uint32_t *offset) {
  *offset = (code >> 10 & 0xfff) * 8;
  return (code & 0xffc003e0) == (0xf9400000 | base << 5);
}
// Instructions a function can begin with that mean the same anywhere: sub sp, stp, add x29, mov
static bool IsMovable(uint32_t code) {
  return (code & 0xff8003ff) == 0xd10003ff || (code & 0xfe400000) == 0xa8000000 || (code & 0xff8003ff) == 0x910003fd ||
         (code & 0xffe0ffe0) == 0xaa0003e0;
}

enum { kJump = 4 };   // instructions: ldr x16, #8; br x16; the address
static void WriteJump(uint32_t *at, const void *to) {
  at[0] = 0x58000050;
  at[1] = 0xd61f0200;
  memcpy(at + 2, &to, sizeof to);
}

// The page the function is on is replaced by a changed copy: the kernel lets a process without the hardened runtime
// run that, but not a page of a signed file that was written to.
bool SpeedUpPathSearch(const struct mach_header_64 *dyld) {
  uint32_t *matches = DyldSymbol(dyld, "__ZNK5dyld416JustInTimeLoader11matchesPathERKNS_12RuntimeStateEPKc");
  const uint32_t *header = DyldSymbol(dyld, "__ZNK5dyld416JustInTimeLoader2mfERKNS_12RuntimeStateE");
  if (!matches || !header || !IsLoad(header[0], 0, &gHeaderOffset) || header[1] != 0xd65f03c0) {
    return false;
  }
  bool found = false;
  for (int i = 0; i < 12 && !found; i++) {   // ldr xN, [x0, #offset]; add x1, x0, wN, uxth
    found = IsLoad(matches[i], 0, &gPathOffset) && matches[i + 1] == (0x8b202001 | (matches[i] & 31) << 16);
  }
  for (int i = 0; i < kJump; i++) {
    found = found && IsMovable(matches[i]);
  }
  vm_address_t page = trunc_page((vm_address_t)matches), copy = 0;
  if (!found || trunc_page((vm_address_t)(matches + kJump) - 1) != page || vm_allocate(mach_task_self(), &copy, 2 * vm_page_size, VM_FLAGS_ANYWHERE)) {
    return false;
  }
  uint32_t *original = (uint32_t *)(copy + vm_page_size);
  memcpy(original, matches, kJump * sizeof *original);
  WriteJump(original + kJump, matches + kJump);
  memcpy((void *)copy, (const void *)page, vm_page_size);
  WriteJump((uint32_t *)(copy + ((vm_address_t)matches - page)), Matches);
  gDyldMatches = (matches_fn)original;
  vm_prot_t now, most;
  if (vm_protect(mach_task_self(), copy, 2 * vm_page_size, 0, VM_PROT_READ | VM_PROT_EXECUTE)) {
    return false;
  }
  sys_icache_invalidate((void *)copy, 2 * vm_page_size);
  kern_return_t kr = vm_remap(mach_task_self(), &page, vm_page_size, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, mach_task_self(), copy, 0, &now, &most, VM_INHERIT_COPY);
  sys_icache_invalidate((void *)page, vm_page_size);
  return kr == KERN_SUCCESS;
}
