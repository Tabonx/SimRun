// reload — replaces code in the running app with newly compiled object files, for `skyroom reload` (docs/hot-reload.md).
//
//   symbols.m   every symbol of the app's images, the private ones included, and the object files they came from
//   object.m    reading an object file, and comparing what two of them define
//   link.m      putting object files into memory, bound to the types and variables the app has
//   compat.m    refusing what the types in memory can't take
//   patch.m     sending the old functions to the new ones
//   renew.m     new types for views whose stored properties changed (RELOAD=1 only)
//   erase.m     letting `body` become any view (RELOAD=1 only)
//   redraw.m    drawing the app again, with uikit.m or appkit.m
//
// `skyroom reload` calls SRReload through a script (objc.send), so there is no protocol of its own.
//
// Env: RELOAD (started for reloading: `skyroom run --reload`), RELOAD_VERBOSE (log timings to stderr),
// SKYROOM_APP (the bundle that was built, when a copy of it runs).
#include "reload.h"
#include <dlfcn.h>
#include <mach/mach_time.h>
#import <objc/runtime.h>

@interface SRReload : NSObject
@end

static NSMutableDictionary<NSString *, NSString *> *gLoaded;   // a source file: the object file last loaded for it
static NSMutableArray<SRObject *> *gObjects;                   // loaded, whose names the symbol table refers to
static BOOL gErasing;
static NSTimeInterval gStarted;

static double Now(void) {
  return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
}

// A build with prefix mapping has other names for its folders (/^src). Next to a target's object files is what
// they stand for.
static NSString *Unmapped(NSString *source, NSString *object) {
  static NSMutableDictionary<NSString *, NSDictionary *> *maps;
  NSString *target = object.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
  maps = maps ?: [NSMutableDictionary dictionary];
  if (!maps[target]) {
    NSData *data = [NSData dataWithContentsOfFile:[target stringByAppendingPathComponent:@"compilation-prefix-map.json"]];
    maps[target] = (data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil) ?: @{};
  }
  for (NSString *name in maps[target]) {
    if ([source hasPrefix:[name stringByAppendingString:@"/"]]) {
      return [maps[target][name] stringByAppendingString:[source substringFromIndex:name.length]];
    }
  }
  return source;
}

static NSString *SourceOf(const SRLinkedObject *object) {
  if (!object->directory || !object->file) {
    return nil;
  }
  return Unmapped([@(object->directory) stringByAppendingPathComponent:@(object->file)], @(object->path));
}

static const char *Suffixed(const char *name, const char *const *suffixes, size_t count) {
  for (size_t i = 0; i < count; i++) {
    if (SRSymbolIs(name, suffixes[i])) {
      return suffixes[i];
    }
  }
  return NULL;
}

// Whether calls to a function of this name can go to its new version. Not when it has a context whose layout only the
// code that made it knows: closures (but see CompareClosures) and local functions, the later parts of async functions
// and coroutines. What was made before goes on with the old code, whose calls reach the new functions.
static BOOL CanRedirect(const char *name) {
  if (strncmp(name, "_$s", 3)) {
    return name[0] == '_' ? !strstr(name, "_block_invoke") && strncmp(name, "___", 3) && !strchr(name, ' ')
                          : (name[0] == '-' || name[0] == '+') && !strstr(name, "_block_invoke");
  }
  static const char *const helpers[] = {"TA", "TR", "Tm", "Ma", "Mr", "Mi", "MU", "Wl", "WT", "Wb", "TY", "TQ"};
  if (strstr(name, ".resume.") || Suffixed(name, helpers, sizeof helpers / sizeof *helpers)) {
    return NO;
  }
  size_t n = strlen(name);
  if (n > 3 && (name[n - 3] == 'w' || !strncmp(name + n - 3, "WO", 2))) {
    return NO;
  }
  for (const char *p = name + 3; *p; p++) {
    BOOL closure = *p == 'U' && (p[1] == '_' || isdigit(p[1])) && p[-1] == 'f';
    BOOL local = *p == 'L' && p[-1] != 'L' && (p[1] == '_' || isdigit(p[1]));
    BOOL part = *p == 'T' && (p[1] == 'Y' || p[1] == 'Q') && isdigit(p[2]);
    if (closure || local || part) {
      const char *q = p + (part ? 2 : 1);
      while (isdigit(*q)) {
        q++;
      }
      if (*q == '_') {
        return NO;
      }
    }
  }
  return YES;
}

static BOOL IsLinkerPrivate(const char *name) {
  return *name == 'l' || *name == 'L';
}

static void EachDefined(SRObject *object, void (^visit)(const struct nlist_64 *symbol, const char *name, BOOL text)) {
  for (uint32_t i = 0; i < object->_symbolCount; i++) {
    const struct nlist_64 *symbol = &object->_symbols[i];
    const char *name = [object nameOf:symbol];
    if (!(symbol->n_type & N_STAB) && (symbol->n_type & N_TYPE) == N_SECT && !IsLinkerPrivate(name)) {
      visit(symbol, name, [object isText:symbol]);
    }
  }
}

// ---------------------------------------------------------------- what changed since the last compilation
typedef struct {
  NSMutableArray<NSString *> *changed, *added, *gone;   // functions; `gone`: the ones other files could call
  NSMutableSet<NSString *> *closures;                      // whose context is as it was
  NSMutableSet<NSString *> *fresh;                         // variables with another initial value, and their once tokens
} SRChanges;

// Global and static variables, by the functions that give their addresses: the storage, and the token of its initializer.
static void EachVariable(SRObject *object, void (^visit)(NSString *storage, NSString *token)) {
  EachDefined(object, ^(const struct nlist_64 *accessor, const char *name, BOOL text) {
    if (!text || !SRSymbolIs(name, "vau")) {
      return;
    }
    NSString *token = nil, *storage = nil;
    uint32_t count;
    const struct relocation_info *relocations = [object relocationsOf:accessor count:&count];
    for (uint32_t i = 0; i < count; i++) {
      const char *target = relocations[i].r_extern ? [object nameOf:&object->_symbols[relocations[i].r_symbolnum]] : "";
      if (SRSymbolIs(target, "_Wz")) {
        token = @(target);
      } else if (SRSymbolIs(target, "vpZ") || SRSymbolIs(target, "vp")) {
        storage = @(target);
      }
    }
    if (storage) {
      visit(storage, token);
    }
  });
}

static void CompareVariables(SRObject *old, SRObject *new, SRChanges *changes) {
  EachVariable(new, ^(NSString *storage, NSString *token) {
    const struct nlist_64 *before = [old symbolNamed:storage.UTF8String], *after = [new symbolNamed:storage.UTF8String];
    if (!before || !after) {
      return;
    }
    BOOL same = SRSameSymbol(old, before, new, after);
    if (same && token) {
      NSString *initializer = [[token substringToIndex:token.length - 1] stringByAppendingString:@"Z"];
      const struct nlist_64 *x = [old symbolNamed:initializer.UTF8String], *y = [new symbolNamed:initializer.UTF8String];
      same = x && y && SRSameSymbol(old, x, new, y);
      for (NSString *closure in changes->changed) {
        same = same && !([closure hasPrefix:storage] && [closure hasSuffix:@"U_"]);
      }
    }
    if (!same) {
      [changes->fresh addObject:storage];
      if (token) {
        [changes->fresh addObject:token];
      }
    }
  });
}

static BOOL IsClosure(NSString *name) {
  static NSRegularExpression *pattern;
  pattern = pattern ?: [NSRegularExpression regularExpressionWithPattern:@"fU[0-9]*_$" options:0 error:nil];
  return [pattern firstMatchInString:name options:0 range:NSMakeRange(0, name.length)] != nil;
}

// The closures in each function: their names start with its name, then they are numbered.
static NSDictionary<NSString *, NSMutableArray<NSString *> *> *Closures(SRObject *object) {
  NSMutableArray<NSString *> *names = [NSMutableArray array];
  EachDefined(object, ^(const struct nlist_64 *symbol, const char *name, BOOL text) {
    if (text && !strncmp(name, "_$s", 3)) {
      [names addObject:@(name)];
    }
  });
  [names sortUsingComparator:^(NSString *a, NSString *b) {
    return [a compare:b options:NSLiteralSearch];
  }];
  NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *closures = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *around = [NSMutableArray array];
  for (NSString *name in names) {
    while (around.count && ![name hasPrefix:around.lastObject]) {
      [around removeLastObject];
    }
    if (!IsClosure(name)) {
      [around addObject:name];
    } else if (around.count) {
      closures[around.lastObject] = closures[around.lastObject] ?: [NSMutableArray array];
      [closures[around.lastObject] addObject:name];
    }
  }
  return closures;
}

// A closure made before can go on with its new code if that is surely the same closure, and it finds its captured
// values where they are: its function has the same closures as before, and the code that unpacks the values is the same.
static void CompareClosures(SRObject *old, SRObject *new, SRChanges *changes) {
  NSDictionary<NSString *, NSArray<NSString *> *> *before = Closures(old), *after = Closures(new);
  for (NSString *function in after) {
    if (![after[function] isEqual:before[function]]) {
      continue;
    }
    for (NSString *closure in after[function]) {
      NSString *unpacks = [closure stringByAppendingString:@"TA"];
      const struct nlist_64 *x = [old symbolNamed:unpacks.UTF8String], *y = [new symbolNamed:unpacks.UTF8String];
      if ((!x && !y) || (x && y && SRSameSymbol(old, x, new, y))) {
        [changes->closures addObject:closure];
      }
    }
  }
}

static void Compare(SRObject *old, SRObject *new, SRChanges *changes) {
  EachDefined(new, ^(const struct nlist_64 *symbol, const char *name, BOOL text) {
    if (text) {
      const struct nlist_64 *before = [old symbolNamed:name];
      if (!before) {
        [changes->added addObject:@(name)];
      } else if (!SRSameSymbol(old, before, new, symbol)) {
        [changes->changed addObject:@(name)];
      }
    }
  });
  EachDefined(old, ^(const struct nlist_64 *symbol, const char *name, BOOL text) {
    if (text && (symbol->n_type & N_EXT) && CanRedirect(name) && ![new symbolNamed:name]) {
      [changes->gone addObject:@(name)];
    }
  });
  CompareClosures(old, new, changes);
  CompareVariables(old, new, changes);
}

// ---------------------------------------------------------------- the app's other object files
// The symbol table of an object file, in `data`.
static const struct symtab_command *SymbolTable(NSString *path, NSData **data) {
  *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedAlways error:nil];
  const struct mach_header_64 *header = (*data).bytes;
  if ((*data).length < sizeof *header || header->magic != MH_MAGIC_64) {
    return NULL;
  }
  const struct load_command *command = (const void *)(header + 1);
  for (uint32_t i = 0; i < header->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
    if (command->cmd == LC_SYMTAB) {
      return (const void *)command;
    }
  }
  return NULL;
}

// Whether an object file defines one of `names`, or else refers to one that it doesn't define.
static BOOL Mentions(NSString *path, NSArray<NSString *> *names, BOOL defining) {
  NSData *data;
  const struct symtab_command *table = SymbolTable(path, &data);
  for (NSString *name in table ? names : @[]) {
    const char *text = name.UTF8String, *strings = (const char *)data.bytes + table->stroff;
    const char *found = memmem(strings, table->strsize, text, strlen(text) + 1);
    const struct nlist_64 *symbols = (const void *)((const char *)data.bytes + table->symoff);
    for (uint32_t i = 0; found && i < table->nsyms; i++) {
      if (!(symbols[i].n_type & N_STAB) && ((symbols[i].n_type & N_TYPE) == (defining ? N_SECT : N_UNDF)) && !strcmp(strings + symbols[i].n_un.n_strx, text)) {
        return YES;
      }
    }
  }
  return NO;
}

// What the app's code came from, the newest object file of each source. `unused`: also those next to them that nothing
// used, which aren't in the debug map.
static NSArray<NSString *> *ObjectPaths(BOOL unused) {
  NSMutableOrderedSet<NSString *> *paths = [NSMutableOrderedSet orderedSet];
  NSMutableSet<NSString *> *directories = [NSMutableSet set];
  size_t count;
  const SRLinkedObject *linked = SRLinkedObjects(&count);
  for (size_t i = 0; i < count; i++) {
    NSString *source = SourceOf(&linked[i]);
    [paths addObject:(source ? gLoaded[source] : nil) ?: @(linked[i].path)];
    [directories addObject:@(linked[i].path).stringByDeletingLastPathComponent];
  }
  [paths addObjectsFromArray:gLoaded.allValues];
  for (NSString *directory in unused ? directories : [NSSet set]) {
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
      [paths addObject:[directory stringByAppendingPathComponent:file]];
    }
  }
  return [paths.array filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"self ENDSWITH '.o'"]];
}

static NSArray<NSString *> *ObjectsNaming(NSArray<NSString *> *names, NSSet<NSString *> *except, BOOL defining) {
  NSMutableArray<NSString *> *found = [NSMutableArray array];
  for (NSString *path in ObjectPaths(defining)) {
    @autoreleasepool {
      if (![except containsObject:path] && Mentions(path, names, defining)) {
        [found addObject:path];
      }
    }
  }
  return found;
}

// Object files that use these types, by their descriptors: the symbols of all that belongs to a type start with its name.
static NSArray<NSString *> *ObjectsUsing(NSArray<NSString *> *descriptors) {
  NSMutableArray<NSString *> *found = [NSMutableArray array];
  for (NSString *path in ObjectPaths(NO)) {
    @autoreleasepool {
      NSData *data;
      const struct symtab_command *table = SymbolTable(path, &data);
      for (NSString *descriptor in table ? descriptors : @[]) {
        const char *strings = (const char *)data.bytes + table->stroff;
        NSUInteger length = descriptor.length - 2;
        const char *at = strings;
        while ((at = memmem(at, strings + table->strsize - at, descriptor.UTF8String, length)) && at[-1]) {
          at++;
        }
        if (at) {
          [found addObject:path];
          break;
        }
      }
    }
  }
  return found;
}

static BOOL LoadLibraries(NSArray<SRObject *> *objects) {
  static NSMutableSet<NSString *> *tried;
  tried = tried ?: [NSMutableSet set];
  BOOL loaded = NO;
  for (SRObject *object in objects) {
    NSArray<NSString *> *options = object.linkerOptions;
    for (NSUInteger i = 0; i < options.count; i++) {
      NSString *path = nil;
      if ([options[i] isEqualToString:@"-framework"] && i + 1 < options.count) {
        NSString *name = options[++i];
        path = [NSString stringWithFormat:@"/System/Library/Frameworks/%@.framework/%@", name, name];
      } else if ([options[i] hasPrefix:@"-lswift"]) {
        path = [NSString stringWithFormat:@"/usr/lib/swift/lib%@.dylib", [options[i] substringFromIndex:2]];
      }
      if (path && ![tried containsObject:path]) {
        [tried addObject:path];
        loaded = dlopen(path.UTF8String, RTLD_NOW | RTLD_GLOBAL) != NULL || loaded;
      }
    }
  }
  return loaded;
}

// ---------------------------------------------------------------- a reload
static NSArray<NSDictionary *> *Blocking(NSArray<NSDictionary *> *differences) {
  return [differences filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"kind != 'opaque'"]];
}

// The function that returns the `some View` of this descriptor: "…FQOMQ" is of "…F", a property's "…vpQOMQ" of "…vg".
static NSString *FunctionOf(NSString *opaque) {
  NSString *name = [opaque substringToIndex:opaque.length - 4];
  return [name hasSuffix:@"vp"] ? [[name substringToIndex:name.length - 1] stringByAppendingString:@"g"] : name;
}

static BOOL IsBody(NSString *opaque) {
  return [opaque containsString:@"4bodyQrvp"] || [opaque containsString:@"4body7contentQr"] || [opaque containsString:@"8makeBody13configurationQr"];
}

// `opaque`: descriptors of the `some View` types that are other types now, which only new code knows how to take.
static NSUInteger Commit(SRLink *link, NSSet<NSString *> *closures, NSArray<NSString *> *opaque, NSMutableSet<Class> *classes, NSMutableArray<NSString *> *missed, NSError **error) {
  static NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *sameContext;   // the versions of a closure that can be the newest
  sameContext = sameContext ?: [NSMutableDictionary dictionary];
  SRPatch *patch = [[SRPatch alloc] init];
  NSUInteger redirected = 0;
  BOOL renews = SRRenewed().count > 0;
  NSMutableSet<NSString *> *retyped = [NSMutableSet set];
  for (NSString *descriptor in opaque) {
    [retyped addObject:FunctionOf(descriptor)];
    [retyped addObject:[FunctionOf(descriptor) stringByAppendingString:@"Tu"]];
  }
  for (SRObject *object in link.objects) {
    EachDefined(object, ^(const struct nlist_64 *symbol, const char *name, BOOL text) {
      if (object.support || (!text && [link bindsToApp:symbol of:object])) {
        return;
      }
      // what is there takes or gives values of the old type, and goes on with those
      if ((renews && SRInvolvesRenewed(name)) || [retyped containsObject:@(name)] || SRInvolvesOpaque(name, opaque)) {
        SRSymbolRetire(name);
      }
    });
  }
  [link registerTypes];
  for (SRObject *object in link.objects) {
    if (object.support) {
      continue;
    }
    __block NSUInteger count = 0;
    EachDefined(object, ^(const struct nlist_64 *symbol, const char *name, BOOL text) {
      uintptr_t new = (uintptr_t)[object loaded:symbol];
      if (!new) {
        return;
      }
      NSString *function = !text && SRSymbolIs(name, "Tu") ? [@(name) substringToIndex:strlen(name) - 2] : @(name);
      if (!CanRedirect(function.UTF8String) && ![closures containsObject:function]) {
        sameContext[function] = text ? @[ @(new) ] : sameContext[function];
        return;
      }
      if (text) {
        BOOL external = (symbol->n_type & (N_EXT | N_PEXT)) || !strncmp(name, "_$s", 3);
        const SRSymbol *old = SRSymbolFind(name);
        if (old && !external && SRSymbolNext(old)) {
          return;   // a C function private to its file, of which there are several
        }
        NSArray<NSNumber *> *reachable = CanRedirect(name) ? nil : !old ? @[] : sameContext[function] ?: @[ @(old->addr) ];
        for (; old; old = SRSymbolNext(old)) {
          if (reachable && ![reachable containsObject:@(old->addr)]) {
            continue;   // a closure from before a change that its context doesn't fit
          }
          if (old->text && [patch redirect:old->addr to:new]) {
            count++;
          } else if (old->text) {
            [missed addObject:@(name)];
          }
        }
        if (reachable) {
          sameContext[function] = [reachable arrayByAddingObject:@(new)];
        }
      } else if (!text && SRSymbolIs(name, "Tu")) {   // an async function's entry and the size of its frame
        for (const SRSymbol *old = SRSymbolFind(name); old; old = SRSymbolNext(old)) {
          int32_t entry[2] = {(int32_t)(new + *(const int32_t *)new - old->addr), ((const int32_t *)new)[1]};
          [patch write:entry length:sizeof entry at:old->addr];
        }
      } else if (!text && SRSymbolIs(name, "Mc")) {
        const SRSymbol *old = SRSymbolFind(name);
        if (!old || !SREraseUpdate(old->addr, new)) {
          SREraseNew(new, patch);
        }
      }
      if (!strncmp(name, "_OBJC_CLASS_$_", 14) && [link bindsToApp:symbol of:object]) {
        [classes addObject:(__bridge Class)(void *)SRSymbolFind(name)->addr];
      }
    });
    redirected += count;
  }
  SRUpdateClasses(link, patch);
  if (![patch apply]) {
    *error = [NSError errorWithDomain:@"SRReload" code:1 userInfo:nil];
    return 0;
  }
  for (SRObject *object in link.objects) {
    EachDefined(object, ^(const struct nlist_64 *symbol, const char *name, BOOL text) {
      if ([object loaded:symbol] && strncmp(name, "ltmp", 4) && ![link bindsToApp:symbol of:object]) {
        SRSymbolAdd(name, (uintptr_t)[object loaded:symbol], text, (symbol->n_type & (N_EXT | N_PEXT)) != 0);
      }
    });
    [gObjects addObject:object];
  }
  return redirected;
}

// Links the objects, with the libraries and other object files of the app that they need. nil: *problem says why
static SRLink *Link(NSMutableArray<SRObject *> *objects, NSMutableSet<NSString *> *fresh, NSDictionary **problem) {
  NSMutableSet<NSString *> *paths = [NSMutableSet setWithArray:[objects valueForKey:@"path"]];
  for (int attempt = 0;; attempt++) {
    SRLink *link = [[SRLink alloc] initWithObjects:objects];
    link.fresh = fresh;
    NSString *error = [link link];
    if (error) {
      [link unmap];
      *problem = @{ @"error" : error };
      return nil;
    }
    if (!link.unresolved.count) {
      return link;
    }
    [link unmap];
    if (LoadLibraries(objects)) {
      continue;
    }
    NSArray<NSString *> *found = attempt < 8 ? ObjectsNaming(link.unresolved.array, paths, YES) : @[];
    if (!found.count) {
      *problem = @{ @"unresolved" : link.unresolved.array };
      return nil;
    }
    for (NSString *path in found) {
      SRObject *object = [[SRObject alloc] initWithPath:path];
      object.support = YES;
      [objects addObject:object];
      [paths addObject:path];
    }
  }
}

// The sources of these object files, but for those that the request has.
static NSArray<NSString *> *Sources(NSArray<NSString *> *paths, NSDictionary *request) {
  NSSet<NSString *> *wanted = [NSSet setWithArray:paths], *have = [NSSet setWithArray:[request[@"objects"] valueForKey:@"source"]];
  NSMutableOrderedSet<NSString *> *sources = [NSMutableOrderedSet orderedSet];
  size_t count;
  const SRLinkedObject *linked = SRLinkedObjects(&count);
  for (size_t i = 0; i < count; i++) {
    NSString *source = SourceOf(&linked[i]);
    if (source && ![have containsObject:source] && [wanted containsObject:gLoaded[source] ?: @(linked[i].path)]) {
      [sources addObject:source];
    }
  }
  for (NSString *source in gLoaded) {
    if (![have containsObject:source] && [wanted containsObject:gLoaded[source]]) {
      [sources addObject:source];
    }
  }
  return sources.array;
}

// Static variables of a renewed type start over.
static NSSet<NSString *> *RenewedVariables(NSArray<SRObject *> *objects) {
  NSMutableSet<NSString *> *names = [NSMutableSet set];
  for (SRObject *object in objects) {
    EachVariable(object, ^(NSString *storage, NSString *token) {
      if (SRInvolvesRenewed(storage.UTF8String)) {
        [names addObject:storage];
        if (token) {
          [names addObject:token];
        }
      }
    });
  }
  return names;
}

static NSDictionary *Load(NSDictionary *request) {
  double started = Now();
  if (!SRSymbolsLoad()) {
    return @{ @"error" : @"the app has no symbols: build it for debugging" };
  }
  double symbols = Now();
  gLoaded = gLoaded ?: [NSMutableDictionary dictionary];
  gObjects = gObjects ?: [NSMutableArray array];
  NSMutableArray<SRObject *> *objects = [NSMutableArray array];
  SRChanges changes = {[NSMutableArray array], [NSMutableArray array], [NSMutableArray array], [NSMutableSet set], [NSMutableSet set]};
  BOOL compared = YES;
  for (NSDictionary *entry in request[@"objects"]) {
    SRObject *object = [[SRObject alloc] initWithPath:entry[@"object"]];
    if (!object) {
      return @{ @"error" : [NSString stringWithFormat:@"%@ isn't an arm64 object file", entry[@"object"]] };
    }
    [objects addObject:object];
    SRObject *baseline = entry[@"baseline"] ? [[SRObject alloc] initWithPath:entry[@"baseline"]] : nil;
    if (baseline) {
      Compare(baseline, object, &changes);
    } else if (entry[@"source"]) {
      compared = compared && [entry[@"new"] boolValue];
    }
  }

  SRRenewNone();
  NSMutableSet<NSString *> *renewed = [NSMutableSet set], *fresh = [changes.fresh mutableCopy];
  SRLink *link = nil;
  NSArray<NSDictionary *> *differences = nil;
  for (;;) {
    NSDictionary *problem = nil;
    link = Link(objects, fresh, &problem);
    if (!link) {
      return problem;
    }
    differences = SRIncompatibilities(link);
    NSArray<NSDictionary *> *blocking = Blocking(differences);
    if (!blocking.count) {
      break;
    }
    [link unmap];
    NSUInteger before = renewed.count;
    for (NSDictionary *difference in blocking) {
      if ([difference[@"kind"] isEqual:@"layout"]) {
        [renewed addObject:difference[@"symbol"]];
      }
    }
    NSString *reason = gErasing && renewed.count > before ? SRRenew(renewed) : @"";
    if (reason) {
      return @{ @"incompatible" : blocking, @"reason" : reason };
    }
    NSArray<NSString *> *dependents = Sources(ObjectsUsing(SRRenewed()), request);
    if (dependents.count) {
      return @{ @"dependents" : dependents };
    }
    [fresh unionSet:RenewedVariables(objects)];
  }
  double linked = Now();

  // code in other files that has the type behind a `some View` built in is loaded again, to see the new one
  NSMutableArray<NSString *> *opaque = [NSMutableArray array];
  for (NSDictionary *difference in differences) {
    if (!IsBody(difference[@"symbol"])) {
      [opaque addObject:difference[@"symbol"]];
    }
  }
  NSSet<NSString *> *paths = [NSSet setWithArray:[objects valueForKey:@"path"]];
  NSArray<NSString *> *again = opaque.count ? ObjectsNaming(opaque, paths, NO) : @[];
  if (again.count) {
    [link unmap];
    return @{ @"again" : again };
  }
  // code in files that weren't compiled again but use what is gone, a function that has got a default argument say
  NSArray<NSString *> *dependents = changes.gone.count ? Sources(ObjectsNaming(changes.gone, paths, NO), request) : @[];
  if (dependents.count) {
    [link unmap];
    return @{ @"dependents" : dependents };
  }
  double checked = Now();

  NSMutableSet<Class> *classes = [NSMutableSet set];
  NSMutableArray<NSString *> *missed = [NSMutableArray array];
  NSError *error = nil;
  NSUInteger redirected = Commit(link, renewed.count ? [NSSet set] : changes.closures, [differences valueForKey:@"symbol"], classes, missed, &error);
  if (error) {
    return @{ @"error" : @"cannot change the app's code in memory; relaunch it" };
  }
  if (compared) {
    [missed filterUsingPredicate:[NSPredicate predicateWithFormat:@"self IN %@", changes.changed]];
  }
  double patched = Now();
  for (NSDictionary *entry in request[@"objects"]) {
    if (entry[@"source"]) {
      gLoaded[entry[@"source"]] = entry[@"object"];
    }
  }
  NSUInteger graphs = SRRedraw(classes);
  if (getenv("RELOAD_VERBOSE")) {
    fprintf(stderr, "[reload] symbols %.0f ms, link %.0f ms, check %.0f ms, patch %.0f ms (%lu functions), redraw %.0f ms (%lu graphs)\n",
            symbols - started, linked - symbols, checked - linked, patched - checked, (unsigned long)redirected, Now() - patched, (unsigned long)graphs);
  }
  return @{
    @"changed" : changes.changed,
    @"added" : changes.added,
    @"fresh" : fresh.allObjects,
    @"compared" : @(compared),
    @"missed" : missed,
    @"renewed" : renewed.count ? SRRenewed() : @[],
  };
}

@implementation SRReload
+ (NSString *)json:(NSDictionary *)value {
  return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:value options:0 error:nil] encoding:NSUTF8StringEncoding];
}

// The files the app was built from, and what has been loaded for them since.
+ (NSString *)info {
  if (!SRSymbolsLoad()) {
    return [self json:@{ @"error" : @"the app has no symbols: build it for debugging" }];
  }
  NSMutableArray *files = [NSMutableArray array];
  size_t count;
  const SRLinkedObject *linked = SRLinkedObjects(&count);
  for (size_t i = 0; i < count; i++) {
    NSString *source = SourceOf(&linked[i]);
    if (source && !strstr(linked[i].path, ".a(")) {
      if (access(linked[i].path, R_OK) && errno == EPERM) {
        NSString *instead = TARGET_OS_OSX ? @"build it with a -derivedDataPath that isn't in Documents, Desktop, Downloads or on another disk" : @"run it without --sandbox";
        return [self json:@{ @"error" : [NSString stringWithFormat:@"its sandbox keeps the app from the object files of its build, such as %s: %@", linked[i].path, instead] }];
      }
      NSMutableDictionary *file = [@{ @"source" : source, @"object" : @(linked[i].path) } mutableCopy];
      file[@"loaded"] = gLoaded[source];
      [files addObject:file];
    }
  }
  NSMutableDictionary *extra = [gLoaded mutableCopy] ?: [NSMutableDictionary dictionary];
  [extra removeObjectsForKeys:[files valueForKey:@"source"]];
  for (NSString *source in extra) {
    [files addObject:@{ @"source" : source, @"loaded" : extra[source] }];
  }
  return [self json:@{
    @"files" : files,
    @"erasing" : @(gErasing),
    @"pid" : @(getpid()),
    @"app" : SRBuiltApp(),
    @"started" : @(gStarted),
  }];
}

+ (NSString *)load:(NSString *)request {
  NSDictionary *value = [NSJSONSerialization JSONObjectWithData:[request dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  return [self json:Load(value)];
}
@end

void SRReloadStart(void) {
  gStarted = NSDate.date.timeIntervalSince1970;
  if (getenv("RELOAD")) {
    double started = Now();
    SREraseBodies();
    gErasing = YES;
    if (getenv("RELOAD_VERBOSE")) {
      fprintf(stderr, "[reload] views' bodies erased in %.1f ms\n", Now() - started);
    }
  }
}
