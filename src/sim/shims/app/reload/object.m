#include "reload.h"
#include <mach-o/arm64/reloc.h>

@implementation SRObject {
  uint32_t *_order;          // symbols that start something, by section and address
  uint32_t _orderCount;
  NSMutableDictionary<NSString *, NSNumber *> *_names;
}

- (instancetype)initWithPath:(NSString *)path {
  if (!(self = [super init])) {
    return nil;
  }
  _path = [path copy];
  _data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedAlways error:nil];
  const uint8_t *base = _data.bytes;
  _header = (const void *)base;
  if (_data.length < sizeof *_header || _header->magic != MH_MAGIC_64 || _header->filetype != MH_OBJECT || _header->cputype != CPU_TYPE_ARM64) {
    return nil;
  }
  const struct load_command *command = (const void *)(_header + 1);
  for (uint32_t i = 0; i < _header->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
    if (command->cmd == LC_SEGMENT_64) {
      const struct segment_command_64 *segment = (const void *)command;
      const struct section_64 *section = (const void *)(segment + 1);
      _sections = calloc(segment->nsects, sizeof *_sections);
      _sectionCount = segment->nsects;
      for (uint32_t s = 0; s < segment->nsects; s++) {
        _sections[s].header = &section[s];
      }
    } else if (command->cmd == LC_SYMTAB) {
      const struct symtab_command *table = (const void *)command;
      _symbols = (const void *)(base + table->symoff);
      _symbolCount = table->nsyms;
      _strings = (const char *)base + table->stroff;
    }
  }
  _names = [NSMutableDictionary dictionaryWithCapacity:_symbolCount];
  _order = malloc((_symbolCount + 1) * sizeof *_order);
  for (uint32_t i = 0; i < _symbolCount; i++) {
    const struct nlist_64 *s = &_symbols[i];
    if ((s->n_type & N_STAB) || (s->n_type & N_TYPE) != N_SECT) {
      continue;
    }
    const char *name = [self nameOf:s];
    if (strncmp(name, "ltmp", 4)) {
      _names[@(name)] = @(i);
      if (!(s->n_desc & N_ALT_ENTRY)) {
        _order[_orderCount++] = i;
      }
    }
  }
  const struct nlist_64 *symbols = _symbols;
  qsort_b(_order, _orderCount, sizeof *_order, ^(const void *a, const void *b) {
    const struct nlist_64 *x = &symbols[*(const uint32_t *)a], *y = &symbols[*(const uint32_t *)b];
    if (x->n_sect != y->n_sect) {
      return x->n_sect < y->n_sect ? -1 : 1;
    }
    return x->n_value < y->n_value ? -1 : x->n_value > y->n_value;
  });
  return self;
}

- (void)dealloc {
  free(_sections);
  free(_order);
}

- (const char *)nameOf:(const struct nlist_64 *)symbol {
  return _strings + symbol->n_un.n_strx;
}

- (const struct nlist_64 *)symbolNamed:(const char *)name {
  NSNumber *index = _names[@(name)];
  return index ? &_symbols[index.unsignedIntValue] : NULL;
}

- (BOOL)isText:(const struct nlist_64 *)symbol {
  return symbol->n_sect && (_sections[symbol->n_sect - 1].header->flags & S_ATTR_PURE_INSTRUCTIONS);
}

- (uint8_t *)loaded:(const struct nlist_64 *)symbol {
  const SRSection *section = &_sections[symbol->n_sect - 1];
  return section->memory ? section->memory + (symbol->n_value - section->header->addr) : NULL;
}

- (uint64_t)endOf:(const struct nlist_64 *)symbol {
  uint32_t low = 0, high = _orderCount;
  while (low < high) {
    uint32_t middle = (low + high) / 2;
    const struct nlist_64 *s = &_symbols[_order[middle]];
    if (s->n_sect < symbol->n_sect || (s->n_sect == symbol->n_sect && s->n_value <= symbol->n_value)) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  if (low < _orderCount && _symbols[_order[low]].n_sect == symbol->n_sect) {
    return _symbols[_order[low]].n_value;
  }
  const struct section_64 *section = _sections[symbol->n_sect - 1].header;
  return section->addr + section->size;
}

// A section's relocations are in descending order of address.
- (const struct relocation_info *)relocationsOf:(const struct nlist_64 *)symbol count:(uint32_t *)count {
  const struct section_64 *section = _sections[symbol->n_sect - 1].header;
  const struct relocation_info *all = (const void *)((const char *)_data.bytes + section->reloff);
  uint32_t (^firstBelow)(uint64_t) = ^(uint64_t address) {
    uint32_t low = 0, high = section->nreloc;
    while (low < high) {
      uint32_t middle = (low + high) / 2;
      if (section->addr + (uint32_t)all[middle].r_address >= address) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  };
  uint32_t from = firstBelow([self endOf:symbol]);
  *count = firstBelow(symbol->n_value) - from;
  return all + from;
}

- (NSArray<NSString *> *)linkerOptions {
  NSMutableArray *options = [NSMutableArray array];
  const struct load_command *command = (const void *)(_header + 1);
  for (uint32_t i = 0; i < _header->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
    if (command->cmd == LC_LINKER_OPTION) {
      const struct linker_option_command *option = (const void *)command;
      const char *text = (const char *)(option + 1);
      for (uint32_t k = 0; k < option->count; k++, text += strlen(text) + 1) {
        [options addObject:@(text)];
      }
    }
  }
  return options;
}
@end

BOOL SRSymbolIs(const char *name, const char *suffix) {
  size_t n = strlen(name), s = strlen(suffix);
  return n >= s && !strcmp(name + n - s, suffix);
}

// What a relocation points at, in words that two compilations of the same source agree on.
static NSString *TargetName(SRObject *object, const struct relocation_info *relocation, uint64_t addend) {
  if (!relocation->r_extern) {
    return [NSString stringWithFormat:@"section %u", relocation->r_symbolnum];
  }
  const struct nlist_64 *target = &object->_symbols[relocation->r_symbolnum];
  const char *name = [object nameOf:target];
  if ((*name == 'l' || *name == 'L') && (target->n_type & N_TYPE) == N_SECT) {
    const struct section_64 *section = object->_sections[target->n_sect - 1].header;
    if ((section->flags & SECTION_TYPE) == S_CSTRING_LITERALS) {
      return @((const char *)object->_data.bytes + section->offset + (target->n_value - section->addr) + addend) ?: @"";
    }
    if (!strncmp(name, "ltmp", 4)) {
      return [NSString stringWithFormat:@"%.16s+%llu", section->sectname, addend];
    }
  }
  size_t n = strlen(name);
  size_t digits = n;
  while (digits && isdigit(name[digits - 1])) {
    digits--;
  }
  if (digits < n && digits && name[digits - 1] == '.') {
    n = digits - 1;
  }
  return [[NSString alloc] initWithBytes:name length:n encoding:NSUTF8StringEncoding];
}

static BOOL Same(SRObject *a, const struct nlist_64 *x, SRObject *b, const struct nlist_64 *y, int depth) {
  const struct section_64 *sa = a->_sections[x->n_sect - 1].header, *sb = b->_sections[y->n_sect - 1].header;
  uint64_t na = [a endOf:x] - x->n_value, nb = [b endOf:y] - y->n_value, n = MIN(na, nb);
  if ((sa->flags & SECTION_TYPE) == S_ZEROFILL || (sb->flags & SECTION_TYPE) == S_ZEROFILL) {
    return (sa->flags & SECTION_TYPE) == (sb->flags & SECTION_TYPE);
  }
  uint32_t ca, cb;
  const struct relocation_info *ra = [a relocationsOf:x count:&ca], *rb = [b relocationsOf:y count:&cb];
  if (ca != cb) {
    return NO;
  }
  const uint8_t *pa = (const uint8_t *)a->_data.bytes + sa->offset + (x->n_value - sa->addr);
  const uint8_t *pb = (const uint8_t *)b->_data.bytes + sb->offset + (y->n_value - sb->addr);
  for (uint64_t i = n; i < na; i++) {
    if (pa[i]) {
      return NO;
    }
  }
  for (uint64_t i = n; i < nb; i++) {
    if (pb[i]) {
      return NO;
    }
  }
  NSMutableIndexSet *gotOffsets = [NSMutableIndexSet indexSet];
  uint64_t addendA = 0, addendB = 0;
  for (uint32_t i = 0; i < ca; i++) {
    uint64_t oa = sa->addr + (uint32_t)ra[i].r_address - x->n_value, ob = sb->addr + (uint32_t)rb[i].r_address - y->n_value;
    if (oa != ob || ra[i].r_type != rb[i].r_type || ra[i].r_length != rb[i].r_length) {
      return NO;
    }
    if (ra[i].r_type == ARM64_RELOC_ADDEND) {
      addendA = ra[i].r_symbolnum;
      addendB = rb[i].r_symbolnum;
      if (addendA != addendB) {
        return NO;
      }
      continue;
    }
    if (ra[i].r_type == ARM64_RELOC_POINTER_TO_GOT) {
      [gotOffsets addIndexesInRange:NSMakeRange(oa, 4)];
    }
    if (![TargetName(a, &ra[i], addendA) isEqualToString:TargetName(b, &rb[i], addendB)]) {
      return NO;
    }
    addendA = addendB = 0;
    const struct nlist_64 *ta = &a->_symbols[ra[i].r_symbolnum], *tb = &b->_symbols[rb[i].r_symbolnum];
    if (depth && ra[i].r_extern && *[a nameOf:ta] == 'l' && (ta->n_type & N_TYPE) == N_SECT && (tb->n_type & N_TYPE) == N_SECT &&
        ta != x && ![a isText:ta] && strncmp([a nameOf:ta], "ltmp", 4) && !Same(a, ta, b, tb, depth - 1)) {
      return NO;
    }
  }
  if (!memcmp(pa, pb, n)) {
    return YES;
  }
  if (!gotOffsets.count) {
    return NO;
  }
  for (uint64_t i = 0; i < n; i++) {
    if (pa[i] != pb[i] && ![gotOffsets containsIndex:i]) {
      return NO;
    }
  }
  return YES;
}

BOOL SRSameSymbol(SRObject *a, const struct nlist_64 *x, SRObject *b, const struct nlist_64 *y) {
  return Same(a, x, b, y, 3);
}
