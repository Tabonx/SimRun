// Puts object files into the app's memory the way dyld and ld would, with one difference: a type, a global variable or a
// class that the app already has keeps its identity. New code is bound to the app's metadata, storage and classes, so
// values made before and after belong to the same types and state stays.
#include "reload.h"
#include <dlfcn.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/arm64/reloc.h>
#include <mach/mach.h>
#import <objc/runtime.h>
#include <sys/mman.h>

enum { STUB_SIZE = 16, SELECTOR_STUB_SIZE = 32 };

typedef struct {
  uintptr_t *addresses, *got, *stubs;
} SRBindings;

@implementation SRLink {
  NSArray<SRObject *> *_objects;
  SRBindings *_bindings;
  NSMutableDictionary<NSString *, NSArray *> *_defined;   // an external name: the object that defines it, the symbol's index
  uint8_t *_text, *_data;
  size_t _textSize, _dataSize;
  uint8_t *_nextStub;
  uintptr_t *_nextSlot;
  NSString *_error;
  BOOL _retained;
}

- (instancetype)initWithObjects:(NSArray<SRObject *> *)objects {
  self = [super init];
  _objects = [objects copy];
  _bindings = calloc(objects.count, sizeof *_bindings);
  _defined = [NSMutableDictionary dictionary];
  _unresolved = [NSMutableOrderedSet orderedSet];
  return self;
}

- (void)dealloc {
  for (NSUInteger i = 0; i < _objects.count; i++) {
    free(_bindings[i].addresses);
    free(_bindings[i].got);
    free(_bindings[i].stubs);
  }
  free(_bindings);
}

- (BOOL)contains:(uintptr_t)addr {
  return addr >= (uintptr_t)_text && addr < (uintptr_t)_data + _dataSize;
}

- (void)retainMemory {
  _retained = YES;
}

- (void)unmap {
  if (_text && !_retained) {
    SRDeallocate(_text, _textSize + _dataSize);
    _text = _data = NULL;
  }
}

static BOOL IsLoadedSection(const struct section_64 *section) {
  return strcmp(section->segname, "__DWARF") && strcmp(section->segname, "__LD") && strncmp(section->segname, "__LLVM", 6) &&
         strcmp(section->sectname, "__eh_frame");
}

static BOOL IsCode(const struct section_64 *section) {
  return (section->flags & S_ATTR_PURE_INSTRUCTIONS) != 0;
}

// Whether a data symbol stands for something with an identity (a type, a protocol, a variable), of which the process
// must have one, as opposed to a constant that only its own code refers to.
static BOOL HasIdentity(const char *name) {
  if (!strncmp(name, "_OBJC_CLASS_$_", 14) || !strncmp(name, "_OBJC_METACLASS_$_", 18) || !strncmp(name, "_OBJC_IVAR_$_", 13)) {
    return YES;
  }
  if (!strncmp(name, "_$s", 3)) {
    static const char *const constants[] = {"Md", "MR", "MD", "MF", "MA", "MQ", "MK", "ML", "WL", "Tu", "Twc"};
    for (size_t i = 0; i < sizeof constants / sizeof *constants; i++) {
      if (SRSymbolIs(name, constants[i])) {
        return NO;
      }
    }
    return YES;
  }
  return name[0] == '_' && name[1] != '_' && strncmp(name, "_OBJC_", 6) && !strpbrk(name, " .") && strncmp(name, "_symbolic", 9);
}

- (BOOL)bindsToApp:(const struct nlist_64 *)symbol of:(SRObject *)object {
  const char *name = [object nameOf:symbol];
  if (object.support) {
    return *name != 'l' && *name != 'L' && !strchr(name, ' ') && SRSymbolFind(name) != NULL;
  }
  if ([object isText:symbol] || !HasIdentity(name) || [_fresh containsObject:@(name)]) {
    return NO;
  }
  const SRSymbol *existing = SRSymbolFind(name);
  BOOL external = (symbol->n_type & (N_EXT | N_PEXT)) != 0;
  return existing && !existing->text && !SRInvolvesRenewed(name) && (external || !strncmp(name, "_$s", 3) || !SRSymbolNext(existing));
}

- (NSString *)link {
  size_t textSize = 0, dataSize = 0;
  for (NSUInteger pass = 0; pass < 2; pass++) {
    size_t text = 0, data = 0;
    for (NSUInteger i = 0; i < _objects.count; i++) {
      SRObject *object = _objects[i];
      for (uint32_t s = 0; s < object->_sectionCount; s++) {
        const struct section_64 *section = object->_sections[s].header;
        if (!IsLoadedSection(section)) {
          continue;
        }
        if ((section->flags & SECTION_TYPE) == S_THREAD_LOCAL_VARIABLES) {
          return [NSString stringWithFormat:@"%@ has thread-local variables, which can't be reloaded", object.path.lastPathComponent];
        }
        size_t *offset = IsCode(section) ? &text : &data;
        size_t alignment = (size_t)1 << section->align;
        *offset = (*offset + alignment - 1) & ~(alignment - 1);
        if (pass) {
          uint8_t *memory = (IsCode(section) ? _text : _data) + *offset;
          object->_sections[s].memory = memory;
          uint32_t type = section->flags & SECTION_TYPE;
          if (type != S_ZEROFILL && type != S_GB_ZEROFILL) {
            memcpy(memory, (const char *)object->_data.bytes + section->offset, section->size);
          }
        }
        *offset += section->size;
      }
    }
    text = (text + 15) & ~(size_t)15;
    data = (data + 15) & ~(size_t)15;
    if (pass) {
      _nextStub = _text + text;
      _nextSlot = (uintptr_t *)(_data + data);
      break;
    }
    size_t symbols = 0;
    for (SRObject *object in _objects) {
      symbols += object->_symbolCount;
    }
    textSize = _textSize = round_page(text + symbols * SELECTOR_STUB_SIZE);
    dataSize = _dataSize = round_page(data + symbols * 2 * sizeof(uintptr_t));
    _text = SRAllocate(textSize + dataSize);
    if (!_text) {
      return @"no memory left near the app's code; relaunch it";
    }
    _data = _text + textSize;
  }

  for (NSUInteger i = 0; i < _objects.count; i++) {
    SRObject *object = _objects[i];
    _bindings[i].addresses = calloc(object->_symbolCount, sizeof(uintptr_t));
    _bindings[i].got = calloc(object->_symbolCount, sizeof(uintptr_t));
    _bindings[i].stubs = calloc(object->_symbolCount, sizeof(uintptr_t));
    for (uint32_t k = 0; k < object->_symbolCount; k++) {
      const struct nlist_64 *symbol = &object->_symbols[k];
      if ((symbol->n_type & N_STAB) || (symbol->n_type & N_TYPE) != N_SECT || !(symbol->n_type & N_EXT)) {
        continue;
      }
      NSString *name = @([object nameOf:symbol]);
      NSArray *other = _defined[name];
      if (!other || [_objects[[other[0] unsignedIntegerValue]] support]) {
        _defined[name] = @[ @(i), @(k) ];
      }
    }
  }
  for (NSUInteger i = 0; i < _objects.count && !_error; i++) {
    for (uint32_t s = 0; s < _objects[i]->_sectionCount && !_error; s++) {
      if (_objects[i]->_sections[s].memory) {
        [self relocate:s of:i];
      }
    }
  }
  if (_error || _unresolved.count) {
    return _error;
  }
  [self bindObjectiveC];
  if (mprotect(_text, _textSize, PROT_READ | PROT_EXEC)) {
    return [NSString stringWithFormat:@"cannot make the new code executable: %s", strerror(errno)];
  }
  sys_icache_invalidate(_text, _textSize);
  return nil;
}

// The image an object file belongs to, for its resources and logs: that of the code it replaces.
- (uintptr_t)imageOf:(SRObject *)object {
  uintptr_t start = 0, end;
  for (uint32_t i = 0; i < object->_symbolCount && !start; i++) {
    const struct nlist_64 *symbol = &object->_symbols[i];
    if (!(symbol->n_type & N_STAB) && (symbol->n_type & N_TYPE) == N_SECT && [object isText:symbol]) {
      for (const SRSymbol *old = SRSymbolFind([object nameOf:symbol]); old && !start; old = SRSymbolNext(old)) {
        SRImageTextRange(old->addr, &start, &end, NULL);
      }
    }
  }
  size_t count;
  const SRLinkedObject *linked = SRLinkedObjects(&count);
  if (!start && count) {
    SRImageTextRange(linked[0].textStart, &start, &end, NULL);
  }
  return start;
}

- (uintptr_t)addressOfUndefined:(const char *)name weak:(BOOL)weak {
  NSArray *defined = _defined[@(name)];
  if (defined) {
    return [self addressOf:[defined[1] unsignedIntValue] in:[defined[0] unsignedIntegerValue]];
  }
  if (!strncmp(name, "_objc_msgSend$", 14)) {
    uint32_t *code = (uint32_t *)_nextStub;
    _nextStub += SELECTOR_STUB_SIZE;
    uintptr_t selector = (uintptr_t)(const void *)sel_getName(sel_registerName(name + 14)), send = (uintptr_t)dlsym(RTLD_DEFAULT, "objc_msgSend");
    code[0] = 0x58000081;   // ldr x1, #16
    code[1] = 0x580000b0;   // ldr x16, #20
    code[2] = 0xd61f0200;   // br x16
    code[3] = 0;
    memcpy(code + 4, &selector, sizeof selector);
    memcpy(code + 6, &send, sizeof send);
    return (uintptr_t)code;
  }
  const SRSymbol *existing = SRSymbolFind(name);
  uintptr_t address = existing ? existing->addr : (uintptr_t)dlsym(RTLD_DEFAULT, name + 1);
  if (!address && !weak) {
    [_unresolved addObject:@(name)];
  }
  return address;
}

- (uintptr_t)addressOf:(uint32_t)index in:(NSUInteger)i {
  uintptr_t *known = &_bindings[i].addresses[index];
  if (*known) {
    return *known;
  }
  SRObject *object = _objects[i];
  const struct nlist_64 *symbol = &object->_symbols[index];
  const char *name = [object nameOf:symbol];
  switch (symbol->n_type & N_TYPE) {
    case N_ABS:
      return *known = symbol->n_value;
    case N_SECT: {
      if (!strncmp(name, "__OBJC_PROTOCOL_$_", 18)) {
        uintptr_t protocol = (uintptr_t)objc_getProtocol(name + 18);
        if (protocol) {
          return *known = protocol;
        }
      }
      if ([self bindsToApp:symbol of:object]) {
        return *known = SRSymbolFind(name)->addr;
      }
      // the other files of this reload may have replaced it: a weak definition, or one this file only supports
      NSArray *defined = (symbol->n_type & N_EXT) ? _defined[@(name)] : nil;
      if (defined && [defined[0] unsignedIntegerValue] != i) {
        return *known = [self addressOf:[defined[1] unsignedIntValue] in:[defined[0] unsignedIntegerValue]];
      }
      return *known = (uintptr_t)[object loaded:symbol];
    }
    default:
      if (!strcmp(name, "___dso_handle")) {
        return *known = [self imageOf:object];
      }
      return *known = [self addressOfUndefined:name weak:(symbol->n_desc & N_WEAK_REF) != 0];
  }
}

- (uintptr_t)slotFor:(uint32_t)index in:(NSUInteger)i {
  uintptr_t *slot = &_bindings[i].got[index];
  if (!*slot) {
    *slot = (uintptr_t)_nextSlot++;
    *(uintptr_t *)*slot = [self addressOf:index in:i];
  }
  return *slot;
}

- (uintptr_t)stubFor:(uint32_t)index in:(NSUInteger)i {
  uintptr_t *stub = &_bindings[i].stubs[index];
  if (!*stub) {
    uint32_t *code = (uint32_t *)_nextStub;
    _nextStub += STUB_SIZE;
    uintptr_t target = [self addressOf:index in:i];
    code[0] = 0x58000050;   // ldr x16, #8
    code[1] = 0xd61f0200;   // br x16
    memcpy(code + 2, &target, sizeof target);
    *stub = (uintptr_t)code;
  }
  return *stub;
}

static uint32_t PageInstruction(uint32_t instruction, uintptr_t at, uintptr_t target) {
  int64_t pages = ((int64_t)(target & ~0xfffull) - (int64_t)(at & ~0xfffull)) >> 12;
  return (instruction & 0x9f00001f) | ((uint32_t)(pages & 3) << 29) | ((uint32_t)((pages >> 2) & 0x7ffff) << 5);
}

static uint32_t OffsetInstruction(uint32_t instruction, uintptr_t target) {
  uint32_t offset = target & 0xfff, shift = 0;
  if ((instruction & 0x3b000000) == 0x39000000) {   // a load or store: its offset counts in units of its size
    shift = instruction >> 30;
    if (!shift && (instruction & 0x04800000) == 0x04800000) {
      shift = 4;
    }
  }
  return (instruction & ~(0xfffu << 10)) | ((offset >> shift) << 10);
}

- (void)relocate:(uint32_t)sectionIndex of:(NSUInteger)i {
  SRObject *object = _objects[i];
  const SRSection *section = &object->_sections[sectionIndex];
  const struct relocation_info *relocations = (const void *)((const char *)object->_data.bytes + section->header->reloff);
  int64_t addend = 0;
  uintptr_t subtract = 0;
  BOOL subtracts = NO;
  for (uint32_t r = 0; r < section->header->nreloc; r++) {
    const struct relocation_info relocation = relocations[r];
    uint8_t *place = section->memory + relocation.r_address;
    uint32_t index = relocation.r_symbolnum;
    if (relocation.r_type == ARM64_RELOC_ADDEND) {
      addend = (int32_t)(index << 8) >> 8;
      continue;
    }
    if (relocation.r_type == ARM64_RELOC_SUBTRACTOR) {
      // the place's own symbol, wherever other code finds the symbol of that name
      subtract = (uintptr_t)[object loaded:&object->_symbols[index]];
      subtracts = YES;
      continue;
    }
    uint32_t instruction;
    memcpy(&instruction, place, sizeof instruction);
    int64_t distance = 0;
    int64_t reach = INT64_MAX;
    switch (relocation.r_type) {
      case ARM64_RELOC_UNSIGNED: {
        uintptr_t target;
        if (relocation.r_extern) {
          target = [self addressOf:index in:i];
        } else {
          const SRSection *other = &object->_sections[index - 1];
          target = (uintptr_t)other->memory - other->header->addr;
        }
        if (relocation.r_length == 3) {
          uint64_t value;
          memcpy(&value, place, 8);
          value += target - subtract;
          memcpy(place, &value, 8);
        } else {
          distance = (int64_t)target - (int64_t)subtract + (int32_t)instruction;
          reach = subtracts ? INT32_MAX : 0;
          int32_t value = (int32_t)distance;
          memcpy(place, &value, 4);
        }
        break;
      }
      case ARM64_RELOC_POINTER_TO_GOT: {
        uintptr_t slot = [self slotFor:index in:i];
        if (relocation.r_pcrel) {
          distance = (int64_t)slot - (int64_t)place;
          int32_t value = (int32_t)distance;
          memcpy(place, &value, 4);
        } else {
          memcpy(place, &slot, 8);
        }
        break;
      }
      case ARM64_RELOC_BRANCH26: {
        uintptr_t target = [self addressOf:index in:i] + addend;
        distance = (int64_t)target - (int64_t)place;
        if (llabs(distance) >= (127 << 20)) {
          target = [self stubFor:index in:i];
          distance = (int64_t)target - (int64_t)place;
        }
        instruction = (instruction & 0xfc000000) | ((uint32_t)(distance / 4) & 0x3ffffff);
        reach = 127 << 20;
        memcpy(place, &instruction, 4);
        break;
      }
      case ARM64_RELOC_PAGE21:
      case ARM64_RELOC_GOT_LOAD_PAGE21: {
        uintptr_t target = relocation.r_type == ARM64_RELOC_PAGE21 ? [self addressOf:index in:i] + addend : [self slotFor:index in:i];
        distance = (int64_t)target - (int64_t)place;
        reach = 0xffff0000;
        instruction = PageInstruction(instruction, (uintptr_t)place, target);
        memcpy(place, &instruction, 4);
        break;
      }
      case ARM64_RELOC_PAGEOFF12:
      case ARM64_RELOC_GOT_LOAD_PAGEOFF12: {
        uintptr_t target = relocation.r_type == ARM64_RELOC_PAGEOFF12 ? [self addressOf:index in:i] + addend : [self slotFor:index in:i];
        instruction = OffsetInstruction(instruction, target);
        memcpy(place, &instruction, 4);
        break;
      }
      default:
        _error = [NSString stringWithFormat:@"unsupported relocation %u in %@", relocation.r_type, object.path.lastPathComponent];
        return;
    }
    if (llabs(distance) > reach && !_unresolved.count) {
      const char *name = relocation.r_extern ? [object nameOf:&object->_symbols[index]] : "";
      _error = [NSString stringWithFormat:@"%s is too far from the new code", name];
      return;
    }
    addend = 0;
    subtract = 0;
    subtracts = NO;
  }
}

- (void)eachSection:(const char *)name visit:(void (^)(SRObject *object, const SRSection *section))visit {
  for (SRObject *object in _objects) {
    for (uint32_t s = 0; s < object->_sectionCount; s++) {
      if (object->_sections[s].memory && !strncmp(object->_sections[s].header->sectname, name, 16)) {
        visit(object, &object->_sections[s]);
      }
    }
  }
}

- (void)bindObjectiveC {
  [self eachSection:"__objc_selrefs" visit:^(SRObject *object, const SRSection *section) {
    SEL *selectors = (SEL *)section->memory;
    for (uint64_t i = 0; i < section->header->size / sizeof *selectors; i++) {
      selectors[i] = sel_registerName(*(const char **)&selectors[i]);
    }
  }];
}

// Records of what is new; the others point out of the new memory, at what the app has registered already.
- (NSData *)newRecords:(const char *)name {
  NSMutableData *addresses = [NSMutableData data];
  [self eachSection:name visit:^(SRObject *object, const SRSection *section) {
    const int32_t *records = (const int32_t *)section->memory;
    for (uint64_t i = 0; i < section->header->size / sizeof *records; i++) {
      uintptr_t target = (uintptr_t)&records[i] + (records[i] & ~3);
      if ([self contains:target]) {
        [addresses appendBytes:&(uintptr_t){target | (records[i] & 3)} length:sizeof(uintptr_t)];
      }
    }
  }];
  return addresses;
}

- (void)registerRecords:(const char *)section with:(const char *)function {
  NSData *addresses = [self newRecords:section];
  size_t count = addresses.length / sizeof(uintptr_t);
  void (*registerRange)(const void *, const void *) = (void (*)(const void *, const void *))dlsym(RTLD_DEFAULT, function);
  if (!count || !registerRange) {
    return;
  }
  int32_t *records = (int32_t *)_nextSlot;
  _nextSlot += (count + 1) / 2;
  for (size_t i = 0; i < count; i++) {
    records[i] = (int32_t)(((const uintptr_t *)addresses.bytes)[i] - (uintptr_t)&records[i]);
  }
  registerRange(records, records + count);
}

- (void)registerTypes {
  [self registerRecords:"__swift5_protos" with:"swift_registerProtocols"];
  [self registerRecords:"__swift5_types" with:"swift_registerTypeMetadataRecords"];
  [self registerRecords:"__swift5_proto" with:"swift_registerProtocolConformances"];
}
@end
