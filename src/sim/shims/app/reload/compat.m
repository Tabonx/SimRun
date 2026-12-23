// What new code expects of the types the app has in memory. A type keeps its identity across a reload, so the new code
// must agree with the app on its layout; where it doesn't, the reload is refused before anything has changed.
#include "reload.h"
#include <dlfcn.h>
#import <objc/runtime.h>

static uintptr_t Relative(uintptr_t at) {
  int32_t offset = *(const int32_t *)at;
  return offset ? at + offset : 0;
}

static uintptr_t RelativeIndirectable(uintptr_t at) {
  uintptr_t target = Relative(at);
  return target & 1 ? *(const uintptr_t *)(target & ~(uintptr_t)1) : target;
}

static SRLink *gLink;   // the one being checked
static NSDictionary<NSNumber *, NSString *> *gNames;

static NSString *NameAt(uintptr_t addr) {
  if (![gLink contains:addr]) {
    const char *name = SRSymbolNameAt(addr);
    return name ? @(name) : nil;
  }
  if (!gNames) {
    NSMutableDictionary *names = [NSMutableDictionary dictionary];
    for (SRObject *object in gLink.objects) {
      for (uint32_t i = 0; i < object->_symbolCount; i++) {
        const struct nlist_64 *symbol = &object->_symbols[i];
        if ((symbol->n_type & N_STAB) || (symbol->n_type & N_TYPE) != N_SECT || !strncmp([object nameOf:symbol], "ltmp", 4)) {
          continue;
        }
        uint8_t *memory = [object loaded:symbol];
        if (memory) {
          names[@((uintptr_t)memory)] = @([object nameOf:symbol]);
        }
      }
    }
    gNames = names;
  }
  return gNames[@(addr)];
}

static BOOL SameOpaqueType(uintptr_t a, uintptr_t b);

// Mangled type names in memory: text with references to descriptors in it.
static BOOL SameText(const uint8_t *a, const uint8_t *b) {
  // a descriptor is referred to directly (1) by a file compiled together with the one that defines it, else indirectly (2)
  while (*a == *b || ((*a == 1 || *a == 2) && (*b == 1 || *b == 2))) {
    uint8_t c = *a++, d = *b++;
    if (!c) {
      return YES;
    }
    if (c >= 0x18 && c <= 0x1f) {
      if (memcmp(a, b, 8)) {
        return NO;
      }
      a += 8;
      b += 8;
    } else if (c < 0x18) {
      int32_t offsetA, offsetB;
      memcpy(&offsetA, a, 4);
      memcpy(&offsetB, b, 4);
      uintptr_t targetA = (uintptr_t)a + offsetA, targetB = (uintptr_t)b + offsetB;
      a += 4;
      b += 4;
      if (c == 2) {
        targetA = *(const uintptr_t *)targetA;
      }
      if (d == 2) {
        targetB = *(const uintptr_t *)targetB;
      }
      if (c > 2) {
        continue;
      }
      if (SRIsRenewed(targetA)) {
        return NO;
      }
      if (targetA == targetB) {
        continue;
      }
      NSString *name = NameAt(targetB);
      if (!name || ![name isEqualToString:NameAt(targetA)]) {
        return NO;
      }
      if (SRSymbolIs(name.UTF8String, "MQ") && !SameOpaqueType(targetA, targetB)) {
        return NO;
      }
    }
  }
  return NO;
}

static const void *TypeNamed(const uint8_t *name) {
  static __attribute__((swiftcall)) const void *(*find)(const uint8_t *, size_t, const void *, const void *);
  if (!find) {
    *(void **)&find = dlsym(RTLD_DEFAULT, "swift_getTypeByMangledNameInContext");
  }
  size_t length = 0;
  while (name[length]) {
    length += name[length] >= 0x18 && name[length] <= 0x1f ? 9 : name[length] < 0x18 ? 5 : 1;
  }
  return find ? find(name, length, NULL, NULL) : NULL;
}

// Another file's `some View` is spelled as that or, if both files were compiled together, as the type it stands for.
static BOOL SameTypeName(const uint8_t *a, const uint8_t *b) {
  if (!a || !b) {
    return a == b;
  }
  if (SameText(a, b)) {
    return YES;
  }
  [gLink retainMemory];   // the runtime keeps what it finds there
  const void *type = TypeNamed(a);
  return type && type == TypeNamed(b);
}

static uintptr_t UnderlyingTypes(uintptr_t descriptor, uint32_t *count) {
  uint32_t flags = *(const uint32_t *)descriptor;
  uintptr_t at = descriptor + 8;
  if (flags & 0x80) {
    const uint16_t *generic = (const uint16_t *)at;
    at += 8 + ((generic[0] + 3) & ~3) + 12 * generic[1];
  }
  *count = flags >> 16;
  return at;
}

static BOOL SameOpaqueType(uintptr_t a, uintptr_t b) {
  uint32_t countA, countB;
  uintptr_t typesA = UnderlyingTypes(a, &countA), typesB = UnderlyingTypes(b, &countB);
  if (countA != countB) {
    return NO;
  }
  for (uint32_t i = 0; i < countA; i++) {
    if (!SameTypeName((const uint8_t *)Relative(typesA + 4 * i), (const uint8_t *)Relative(typesB + 4 * i))) {
      return NO;
    }
  }
  return YES;
}

static NSArray<NSString *> *FieldNames(uintptr_t fields) {
  NSMutableArray *names = [NSMutableArray array];
  uint16_t size = *(const uint16_t *)(fields + 10);
  for (uint32_t i = 0; i < *(const uint32_t *)(fields + 12); i++) {
    const char *name = (const char *)Relative(fields + 16 + i * size + 8);
    [names addObject:name ? @(name) : @""];
  }
  return names;
}

static NSString *FieldDifference(uintptr_t a, uintptr_t b) {
  if (!a || !b) {
    return a == b ? nil : @"its layout changed";
  }
  uint16_t kind = *(const uint16_t *)(b + 8), size = *(const uint16_t *)(b + 10);
  BOOL cases = kind == 2 || kind == 3;
  NSArray<NSString *> *before = FieldNames(a), *after = FieldNames(b);
  NSMutableArray<NSString *> *notes = [NSMutableArray array];
  for (NSString *name in after) {
    if (![before containsObject:name]) {
      [notes addObject:[NSString stringWithFormat:@"%@ '%@' was added", cases ? @"case" : @"stored property", name]];
    }
  }
  for (NSString *name in before) {
    if (![after containsObject:name]) {
      [notes addObject:[NSString stringWithFormat:@"%@ '%@' was removed", cases ? @"case" : @"stored property", name]];
    }
  }
  if (!notes.count && ![before isEqualToArray:after]) {
    [notes addObject:cases ? @"its cases are in another order" : @"its stored properties are in another order"];
  }
  for (NSUInteger i = 0; i < after.count && !notes.count; i++) {
    uintptr_t x = a + 16 + i * size, y = b + 16 + i * size;
    if ((*(const uint32_t *)x ^ *(const uint32_t *)y) & 1 || !SameTypeName((const uint8_t *)Relative(x + 4), (const uint8_t *)Relative(y + 4))) {
      [notes addObject:[NSString stringWithFormat:@"%@ '%@' has another type", cases ? @"case" : @"stored property", after[i]]];
    }
  }
  return notes.count ? [notes componentsJoinedByString:@", "] : nil;
}

// A class's own overridable methods have their slots in its metadata by the order of their method descriptors.
static NSDictionary *MethodDifference(SRObject *object, const struct nlist_64 *descriptor, uintptr_t existing, uintptr_t replacement) {
  NSMutableDictionary<NSNumber *, NSString *> *after = [NSMutableDictionary dictionary], *before = [NSMutableDictionary dictionary];
  uint64_t end = [object endOf:descriptor];
  const char *type = [object nameOf:descriptor];
  int typeLength = (int)strlen(type) - 2;
  for (uint32_t i = 0; i < object->_symbolCount; i++) {
    const struct nlist_64 *symbol = &object->_symbols[i];
    if (!(symbol->n_type & N_STAB) && symbol->n_sect == descriptor->n_sect && symbol->n_value > descriptor->n_value && symbol->n_value < end &&
        SRSymbolIs([object nameOf:symbol], "Tq")) {
      after[@(symbol->n_value - descriptor->n_value)] = @([object nameOf:symbol]);
    }
  }
  uintptr_t size = MAX(end - descriptor->n_value, 0x40) + 0x1000;
  for (uintptr_t offset = 40; offset < size; offset += 4) {
    const char *name = SRSymbolNameAt(existing + offset);
    if (!name) {
      continue;
    }
    if (!SRSymbolIs(name, "Tq")) {
      break;
    }
    if (!strncmp(name, type, typeLength)) {
      before[@(offset)] = @(name);
    }
  }
  if ([before isEqualToDictionary:after]) {
    return nil;
  }
  NSSet *old = [NSSet setWithArray:before.allValues], *new = [NSSet setWithArray:after.allValues];
  NSMutableSet *added = [new mutableCopy], *removed = [old mutableCopy];
  [added minusSet:old];
  [removed minusSet:new];
  return @{ @"kind" : @"methods", @"symbol" : @([object nameOf:descriptor]), @"object" : object.path, @"added" : added.allObjects, @"removed" : removed.allObjects };
}

static NSDictionary *TypeDifference(SRObject *object, const struct nlist_64 *symbol, uintptr_t existing, uintptr_t replacement) {
  uint32_t flagsA = *(const uint32_t *)existing, flagsB = *(const uint32_t *)replacement;
  NSString *detail = (flagsA & 0xff) != (flagsB & 0xff) ? @"it became another kind of type"
                                                       : FieldDifference(Relative(existing + 16), Relative(replacement + 16));
  if (detail) {
    return @{ @"kind" : @"layout", @"symbol" : @([object nameOf:symbol]), @"object" : object.path, @"detail" : detail };
  }
  return (flagsB & 0x1f) == 16 ? MethodDifference(object, symbol, existing, replacement) : nil;
}

// The types a conformance chose for the protocol's associated types, `body`'s among them.
static BOOL SameAssociatedTypes(uintptr_t a, uintptr_t b) {
  uint32_t flags = *(const uint32_t *)(b + 12);
  if (flags != *(const uint32_t *)(a + 12) || !(flags & (1 << 16))) {
    return YES;
  }
  size_t offset = 16 + ((flags >> 6) & 1) * 4 + ((flags >> 8) & 0xff) * 12;
  uint32_t count = *(const uint32_t *)(b + offset);
  if (count != *(const uint32_t *)(a + offset)) {
    return YES;
  }
  for (uint32_t i = 0; i < count; i++) {
    uintptr_t x = a + offset + 4 + i * 8, y = b + offset + 4 + i * 8;
    uintptr_t requirement = RelativeIndirectable(y);
    BOOL associatedType = requirement && (*(const uint32_t *)requirement & 0xf) == 7;
    if (associatedType && !SameTypeName((const uint8_t *)(Relative(x + 4) & ~(uintptr_t)1), (const uint8_t *)(Relative(y + 4) & ~(uintptr_t)1))) {
      return NO;
    }
  }
  return YES;
}

// A renewed type can't be in what the app calls through a table that it keeps: a class's methods, or how another type
// meets a protocol. The symbol of the function, or nil.
static NSString *RenewalProblem(const char *name) {
  NSString *descriptor = [@(name) stringByAppendingString:@"Tq"];
  if (SRSymbolFind(descriptor.UTF8String)) {
    return @(name);
  }
  size_t length = strlen(name);
  if (length > 2 && SRSymbolIs(name, "TW") && SRSymbolFind(name)) {
    for (NSString *renewed in SRRenewed()) {   // its own conformance starts with its name
      if (!strncmp(name, renewed.UTF8String, renewed.length - 2)) {
        return nil;
      }
    }
    return @(name);
  }
  return nil;
}

NSArray<NSDictionary *> *SRIncompatibilities(SRLink *link) {
  NSMutableArray *found = [NSMutableArray array];
  gLink = link;
  gNames = nil;
  for (SRObject *object in link.objects) {
    if (object.support) {
      continue;
    }
    void (^add)(NSString *, const char *) = ^(NSString *kind, const char *name) {
      [found addObject:@{ @"kind" : kind, @"symbol" : @(name), @"object" : object.path }];
    };
    for (uint32_t i = 0; i < object->_symbolCount; i++) {
      const struct nlist_64 *symbol = &object->_symbols[i];
      const char *name = [object nameOf:symbol];
      if ((symbol->n_type & N_STAB) || (symbol->n_type & N_TYPE) != N_SECT || strncmp(name, "_$s", 3)) {
        continue;
      }
      if (SRInvolvesRenewed(name)) {
        NSString *problem = RenewalProblem(name);
        if (problem) {
          [found addObject:@{ @"kind" : @"renewal", @"symbol" : problem, @"object" : object.path }];
        }
        continue;
      }
      BOOL type = SRSymbolIs(name, "Mn"), protocol = SRSymbolIs(name, "Mp"), conformance = SRSymbolIs(name, "Mc"), opaque = SRSymbolIs(name, "MQ");
      const SRSymbol *existing = type || protocol || conformance || opaque ? SRSymbolFind(name) : NULL;
      uintptr_t replacement = (uintptr_t)[object loaded:symbol];
      if (!existing || !replacement || existing->text) {
        continue;
      }
      if (type) {
        NSDictionary *difference = TypeDifference(object, symbol, existing->addr, replacement);
        if (difference) {
          [found addObject:difference];
        }
      } else if (protocol && memcmp((const void *)(existing->addr + 12), (const void *)(replacement + 12), 8)) {
        add(@"protocol", name);
      } else if (conformance && !SREraseCovers(existing->addr) && !SameAssociatedTypes(existing->addr, replacement)) {
        add(@"body", name);
      } else if (opaque && !SameOpaqueType(existing->addr, replacement)) {
        add(@"opaque", name);
      }
    }
  }
  gLink = nil;
  gNames = nil;
  return found;
}

// New overrides and @objc methods: into the class's slots, and to the Objective-C runtime.
void SRUpdateClasses(SRLink *link, SRPatch *patch) {
  for (SRObject *object in link.objects) {
    if (object.support) {
      continue;
    }
    for (uint32_t i = 0; i < object->_symbolCount; i++) {
      const struct nlist_64 *symbol = &object->_symbols[i];
      const char *name = [object nameOf:symbol];
      if ((symbol->n_type & N_STAB) || (symbol->n_type & N_TYPE) != N_SECT) {
        continue;
      }
      BOOL swift = !strncmp(name, "_$s", 3) && SRSymbolIs(name, "CN");
      if ((!swift && strncmp(name, "_OBJC_CLASS_$_", 14)) || ![link bindsToApp:symbol of:object]) {
        continue;
      }
      uintptr_t existing = SRSymbolFind(name)->addr, replacement = (uintptr_t)[object loaded:symbol];
      if (swift) {
        uint64_t size = [object endOf:symbol] - symbol->n_value;
        for (uint64_t offset = 5 * sizeof(uintptr_t); offset + sizeof(uintptr_t) <= size; offset += sizeof(uintptr_t)) {
          uintptr_t code = *(const uintptr_t *)(replacement + offset);
          if ([link contains:code] && code != *(const uintptr_t *)(existing + offset)) {
            [patch write:&code length:sizeof code at:existing + offset];
          }
        }
      }
      for (int meta = 0; meta < 2; meta++) {
        uintptr_t class = meta ? *(const uintptr_t *)replacement : replacement;
        if (![link contains:class]) {
          continue;
        }
        uintptr_t data = *(const uintptr_t *)(class + 32) & 0x7ffffffffff8;
        uintptr_t methods = data ? *(const uintptr_t *)(data + 32) : 0;
        if (!methods) {
          continue;
        }
        Class target = meta ? object_getClass((__bridge Class)(void *)existing) : (__bridge Class)(void *)existing;
        uint32_t entrySize = *(const uint32_t *)methods & 0xfffc, count = *(const uint32_t *)(methods + 4);
        for (uint32_t m = 0; m < count && entrySize == 24; m++) {
          const uintptr_t *method = (const uintptr_t *)(methods + 8 + m * 24);
          class_replaceMethod(target, sel_registerName((const char *)method[0]), (IMP)method[2], (const char *)method[1]);
        }
      }
    }
  }
}
