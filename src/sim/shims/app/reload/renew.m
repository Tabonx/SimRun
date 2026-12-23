#include "reload.h"
#include <dlfcn.h>

static NSMutableDictionary<NSString *, NSNumber *> *gRenewed;   // a descriptor's symbol: where it is
static NSMutableArray<NSString *> *gTypes;                      // demangled
static NSMutableArray<NSString *> *gNested;                     // types inside of those, which stay
static NSMutableDictionary<NSString *, NSNumber *> *gInvolved;

static uintptr_t Relative(uintptr_t at) {
  int32_t offset = *(const int32_t *)at;
  return offset ? at + offset : 0;
}

static NSString *Demangled(const char *symbol) {
  static char *(*demangle)(const char *, size_t, char *, size_t *, uint32_t);
  if (!demangle) {
    demangle = (char *(*)(const char *, size_t, char *, size_t *, uint32_t))dlsym(RTLD_DEFAULT, "swift_demangle");
  }
  char *text = demangle(symbol + 1, strlen(symbol + 1), NULL, NULL, 0);
  NSString *result = text ? @(text) : @"";
  free(text);
  return result;
}

static NSString *TypeOf(NSString *descriptor) {
  return [Demangled(descriptor.UTF8String) stringByReplacingOccurrencesOfString:@"nominal type descriptor for " withString:@""];
}

void SRRenewNone(void) {
  gRenewed = nil;
  gTypes = nil;
  gNested = nil;
  gInvolved = nil;
}

NSArray<NSString *> *SRRenewed(void) {
  return gRenewed.allKeys ?: @[];
}

BOOL SRIsRenewed(uintptr_t descriptor) {
  return gRenewed.count && [gRenewed.allValues containsObject:@(descriptor)];
}

static BOOL Contains(NSString *text, NSString *type) {
  NSCharacterSet *identifier = NSCharacterSet.alphanumericCharacterSet;
  NSRange rest = NSMakeRange(0, text.length), found;
  while ((found = [text rangeOfString:type options:NSLiteralSearch range:rest]).location != NSNotFound) {
    NSUInteger end = NSMaxRange(found);
    unichar next = end < text.length ? [text characterAtIndex:end] : 0;
    if (![identifier characterIsMember:next] && next != '_') {
      return YES;
    }
    rest = NSMakeRange(end, text.length - end);
  }
  return NO;
}

BOOL SRInvolvesRenewed(const char *symbol) {
  if (!gRenewed.count || strncmp(symbol, "_$s", 3)) {
    return NO;
  }
  NSString *key = @(symbol);
  if (gInvolved[key]) {
    return gInvolved[key].boolValue;
  }
  NSString *text = Demangled(symbol);
  if (SRSymbolIs(symbol, "vpZ") || SRSymbolIs(symbol, "vp")) {   // a variable stays if its own type does
    NSRange colon = [text rangeOfString:@" : "];
    text = colon.location == NSNotFound ? text : [text substringFromIndex:NSMaxRange(colon)];
  }
  for (NSString *nested in gNested) {
    text = [text stringByReplacingOccurrencesOfString:nested withString:@""];
  }
  BOOL involved = NO;
  for (NSString *type in gTypes) {
    involved = involved || Contains(text, type);
  }
  gInvolved[key] = @(involved);
  return involved;
}

BOOL SRInvolvesOpaque(const char *symbol, NSArray<NSString *> *descriptors) {
  if (!descriptors.count || strncmp(symbol, "_$s", 3) || !strstr(symbol, "QO")) {
    return NO;
  }
  NSString *text = Demangled(symbol);
  for (NSString *descriptor in descriptors) {
    if ([text containsString:[Demangled(descriptor.UTF8String) stringByReplacingOccurrencesOfString:@"opaque type descriptor for " withString:@""]]) {
      return YES;
    }
  }
  return NO;
}

static BOOL Mentions(uintptr_t name) {
  for (const uint8_t *p = (const uint8_t *)name; p && *p;) {
    uint8_t c = *p++;
    if (c >= 0x18 && c <= 0x1f) {
      p += 8;
    } else if (c < 0x18) {
      uintptr_t target = Relative((uintptr_t)p);
      if (target && (c == 1 || c == 2) && SRIsRenewed(c == 2 ? *(const uintptr_t *)target : target)) {
        return YES;
      }
      p += 4;
    }
  }
  return NO;
}

static BOOL Holds(uintptr_t descriptor) {
  uintptr_t fields = Relative(descriptor + 16);
  uint16_t size = fields ? *(const uint16_t *)(fields + 10) : 0;
  for (uint32_t i = 0; fields && i < *(const uint32_t *)(fields + 12); i++) {
    if (Mentions(Relative(fields + 16 + i * size + 4))) {
      return YES;
    }
  }
  return (*(const uint32_t *)descriptor & 0x1f) == 16 && Mentions(Relative(descriptor + 20));   // a superclass's argument
}

NSString *SRRenew(NSSet<NSString *> *descriptors) {
  SRRenewNone();
  gRenewed = [NSMutableDictionary dictionary];
  gTypes = [NSMutableArray array];
  gNested = [NSMutableArray array];
  gInvolved = [NSMutableDictionary dictionary];
  NSMutableArray<NSValue *> *all = [NSMutableArray array];
  SRSymbolsEach("Mn", ^(const SRSymbol *symbol) {
    if (!strncmp(symbol->name, "_$s", 3)) {
      [all addObject:[NSValue valueWithBytes:symbol objCType:@encode(SRSymbol)]];
    }
  });
  __block NSString *reason = nil;
  for (NSUInteger before = NSNotFound; before != gRenewed.count && !reason;) {
    before = gRenewed.count;
    for (NSValue *value in all) {
      SRSymbol symbol;
      [value getValue:&symbol size:sizeof symbol];
      NSString *name = @(symbol.name);
      if (gRenewed[name] || (![descriptors containsObject:name] && !Holds(symbol.addr))) {
        continue;
      }
      uint32_t kind = *(const uint32_t *)symbol.addr & 0x1f;
      if ((kind != 17 && kind != 18) || !SREraseIsView(symbol.addr)) {
        reason = [descriptors containsObject:name] ? @"" : [NSString stringWithFormat:@"%@ holds it", TypeOf(name)];
        break;
      }
      gRenewed[name] = @(symbol.addr);
      [gTypes addObject:TypeOf(name)];
    }
  }
  for (NSValue *value in reason ? @[] : all) {
    SRSymbol symbol;
    [value getValue:&symbol size:sizeof symbol];
    NSString *type = gRenewed[@(symbol.name)] ? @"" : TypeOf(@(symbol.name));
    for (NSString *renewed in gTypes) {
      if ([type hasPrefix:[renewed stringByAppendingString:@"."]]) {
        [gNested addObject:type];
        break;
      }
    }
  }
  if (reason) {
    SRRenewNone();
  }
  return reason;
}
