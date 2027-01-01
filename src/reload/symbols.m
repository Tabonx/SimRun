#include "reload.h"
#include <mach-o/dyld.h>
#include <mach-o/stab.h>

static SRSymbol *gSymbols;
static size_t gCount, gCapacity;
static int32_t *gBuckets;
static uint32_t gMask;
static SRLinkedObject *gObjects;
static size_t gObjectCount;

static uint32_t Hash(const char *s) {
  uint64_t h = 0xcbf29ce484222325, w;
  size_t n = strlen(s);
  for (; n >= 8; n -= 8, s += 8) {
    memcpy(&w, s, 8);
    h = (h ^ w) * 0x9e3779b97f4a7c15;
    h ^= h >> 29;
  }
  for (; n; n--, s++) {
    h = (h ^ (uint8_t)*s) * 0x100000001b3;
  }
  return (uint32_t)(h ^ (h >> 32));
}

NSString *SRBuiltApp(void) {
  const char *built = getenv("SKYROOM_APP");
  return built ? @(built) : NSBundle.mainBundle.bundlePath;
}

static NSString *FolderOf(NSString *app) {
  char real[PATH_MAX];
  NSString *folder = app.stringByDeletingLastPathComponent;
  return [realpath(folder.fileSystemRepresentation, real) ? @(real) : folder stringByAppendingString:@"/"];
}

void SRAppImages(void (^visit)(const struct mach_header_64 *, intptr_t, const char *)) {
  static NSMutableIndexSet *indexes;
  static uint32_t seen;
  static NSArray<NSString *> *folders;   // of the app that runs, and of the build: a copy takes packages' frameworks from there
  indexes = indexes ?: [NSMutableIndexSet indexSet];
  folders = folders ?: @[ FolderOf(NSBundle.mainBundle.bundlePath), FolderOf(SRBuiltApp()) ];
  for (; seen < _dyld_image_count(); seen++) {
    char real[PATH_MAX];
    const char *path = _dyld_get_image_name(seen), *name = strrchr(path, '/');
    if (name && strcmp(name, "/__preview.dylib") && realpath(path, real)) {
      NSString *image = @(real);
      if ([image hasPrefix:folders[0]] || [image hasPrefix:folders[1]]) {
        [indexes addIndex:seen];
      }
    }
  }
  [indexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
    visit((const struct mach_header_64 *)_dyld_get_image_header((uint32_t)i), _dyld_get_image_vmaddr_slide((uint32_t)i), _dyld_get_image_name((uint32_t)i));
  }];
}

static void EachCommand(const struct mach_header_64 *header, void (^visit)(const struct load_command *)) {
  const struct load_command *command = (const void *)(header + 1);
  for (uint32_t i = 0; i < header->ncmds; i++) {
    visit(command);
    command = (const void *)((const char *)command + command->cmdsize);
  }
}

static void Insert(SRSymbol symbol) {
  if (gCount == gCapacity) {
    gCapacity = gCapacity ? gCapacity * 2 : 4096;
    gSymbols = realloc(gSymbols, gCapacity * sizeof *gSymbols);
  }
  uint32_t bucket = symbol.hash & gMask;
  symbol.next = gBuckets[bucket];
  gSymbols[gCount] = symbol;
  gBuckets[bucket] = (int32_t)gCount++;
}

static void LoadObjects(const struct nlist_64 *symbols, uint32_t count, const char *strings, intptr_t slide) {
  const char *directory = NULL, *file = NULL;
  SRLinkedObject current = {0};
  for (uint32_t i = 0; i < count; i++) {
    const char *name = strings + symbols[i].n_un.n_strx;
    switch (symbols[i].n_type) {
      case N_SO:
        if (*name && name[strlen(name) - 1] == '/') {
          directory = name;
        } else if (*name) {
          file = name;
        } else if (current.path) {
          gObjects = realloc(gObjects, (gObjectCount + 1) * sizeof *gObjects);
          gObjects[gObjectCount++] = current;
          current = (SRLinkedObject){0};
        }
        break;
      case N_OSO:
        current = (SRLinkedObject){.path = name, .directory = directory, .file = file, .textStart = UINTPTR_MAX};
        break;
      case N_BNSYM:
        current.textStart = MIN(current.textStart, symbols[i].n_value + slide);
        current.textEnd = MAX(current.textEnd, symbols[i].n_value + slide + 1);
        break;
    }
  }
}

BOOL SRSymbolsLoad(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    __block size_t total = 0;
    SRAppImages(^(const struct mach_header_64 *header, intptr_t slide, const char *path) {
      EachCommand(header, ^(const struct load_command *command) {
        if (command->cmd == LC_SYMTAB) {
          total += ((const struct symtab_command *)command)->nsyms;
        }
      });
    });
    uint32_t size = 1 << 16;
    while (size < total) {
      size <<= 1;
    }
    gMask = size - 1;
    gBuckets = malloc(size * sizeof *gBuckets);
    memset(gBuckets, 0xff, size * sizeof *gBuckets);
    SRAppImages(^(const struct mach_header_64 *header, intptr_t slide, const char *path) {
      __block const struct symtab_command *table = NULL;
      __block uintptr_t linkedit = 0;
      __block uint32_t sectionCount = 0;
      uint64_t words[4] = {0}, *textSections = words;
      EachCommand(header, ^(const struct load_command *command) {
        if (command->cmd == LC_SYMTAB) {
          table = (const void *)command;
        }
        if (command->cmd == LC_SEGMENT_64) {
          const struct segment_command_64 *segment = (const void *)command;
          if (!strcmp(segment->segname, SEG_LINKEDIT)) {
            linkedit = segment->vmaddr + slide - segment->fileoff;
          }
          const struct section_64 *section = (const void *)(segment + 1);
          for (uint32_t i = 0; i < segment->nsects; i++) {
            sectionCount++;
            if (section[i].flags & S_ATTR_PURE_INSTRUCTIONS) {
              textSections[sectionCount / 64] |= 1ull << (sectionCount % 64);
            }
          }
        }
      });
      if (!table || !linkedit) {
        return;
      }
      const struct nlist_64 *symbols = (const void *)(linkedit + table->symoff);
      const char *strings = (const char *)(linkedit + table->stroff);
      for (uint32_t i = 0; i < table->nsyms; i++) {
        const struct nlist_64 *s = &symbols[i];
        if ((s->n_type & N_STAB) || (s->n_type & N_TYPE) != N_SECT) {
          continue;
        }
        const char *name = strings + s->n_un.n_strx;
        Insert((SRSymbol){.name = name, .addr = s->n_value + slide, .hash = Hash(name), .external = (s->n_type & (N_EXT | N_PEXT)) != 0,
                          .text = (textSections[s->n_sect / 64] >> (s->n_sect % 64)) & 1});
      }
      LoadObjects(symbols, table->nsyms, strings, slide);
    });
  });
  return gCount > 0;
}

const SRSymbol *SRSymbolFind(const char *name) {
  uint32_t hash = Hash(name);
  for (int32_t i = gBuckets[hash & gMask]; i >= 0; i = gSymbols[i].next) {
    if (gSymbols[i].hash == hash && !gSymbols[i].retired && !strcmp(gSymbols[i].name, name)) {
      return &gSymbols[i];
    }
  }
  return NULL;
}

const SRSymbol *SRSymbolNext(const SRSymbol *symbol) {
  for (int32_t i = symbol->next; i >= 0; i = gSymbols[i].next) {
    if (gSymbols[i].hash == symbol->hash && !gSymbols[i].retired && !strcmp(gSymbols[i].name, symbol->name)) {
      return &gSymbols[i];
    }
  }
  return NULL;
}

void SRSymbolAdd(const char *name, uintptr_t addr, bool text, bool external) {
  Insert((SRSymbol){.name = name, .addr = addr, .hash = Hash(name), .text = text, .external = external});
}

void SRSymbolRetire(const char *name) {
  const SRSymbol *symbol;
  while ((symbol = SRSymbolFind(name))) {
    gSymbols[symbol - gSymbols].retired = true;
  }
}

void SRSymbolsEach(const char *suffix, void (^visit)(const SRSymbol *)) {
  size_t n = strlen(suffix);
  for (size_t i = 0; i < gCount; i++) {
    size_t length = strlen(gSymbols[i].name);
    if (length > n && !strcmp(gSymbols[i].name + length - n, suffix) && SRSymbolFind(gSymbols[i].name) == &gSymbols[i]) {
      visit(&gSymbols[i]);
    }
  }
}

const char *SRSymbolNameAt(uintptr_t addr) {
  static NSMutableDictionary<NSNumber *, NSNumber *> *index;
  static size_t indexed;
  index = index ?: [NSMutableDictionary dictionary];
  static uint32_t *sorted;
  if (indexed != gCount) {
    sorted = realloc(sorted, gCount * sizeof *sorted);
    for (size_t i = 0; i < gCount; i++) {
      sorted[i] = (uint32_t)i;
    }
    qsort_b(sorted, gCount, sizeof *sorted, ^(const void *a, const void *b) {
      uintptr_t x = gSymbols[*(const uint32_t *)a].addr, y = gSymbols[*(const uint32_t *)b].addr;
      return x < y ? -1 : x > y;
    });
    indexed = gCount;
  }
  size_t low = 0, high = gCount;
  while (low < high) {
    size_t middle = (low + high) / 2;
    if (gSymbols[sorted[middle]].addr < addr) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low < gCount && gSymbols[sorted[low]].addr == addr ? gSymbols[sorted[low]].name : NULL;
}

const SRLinkedObject *SRLinkedObjects(size_t *count) {
  *count = gObjectCount;
  return gObjects;
}

BOOL SRImageTextRange(uintptr_t addr, uintptr_t *start, uintptr_t *end, uintptr_t *used) {
  __block BOOL found = NO;
  SRAppImages(^(const struct mach_header_64 *header, intptr_t slide, const char *path) {
    EachCommand(header, ^(const struct load_command *command) {
      const struct segment_command_64 *segment = (const void *)command;
      if (command->cmd == LC_SEGMENT_64 && !strcmp(segment->segname, SEG_TEXT) && addr >= segment->vmaddr + slide &&
          addr < segment->vmaddr + slide + segment->vmsize) {
        *start = segment->vmaddr + slide;
        *end = *start + segment->vmsize;
        const struct section_64 *last = (const struct section_64 *)(segment + 1) + segment->nsects - 1;
        if (used) {
          *used = last->addr + last->size + slide;
        }
        found = YES;
      }
    });
  });
  return found;
}
