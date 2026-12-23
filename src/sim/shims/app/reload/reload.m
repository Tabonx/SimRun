// reload — app.dylib module: replaces code in the running app with newly compiled object files, for `simrun reload`
// (docs/hot-reload.md).
//
//   symbols.m   every symbol of the app's images, the private ones included, and the object files they came from
//   object.m    reading an object file, and comparing what two of them define
//   link.m      putting object files into memory, bound to the types and variables the app has
//   compat.m    refusing what the types in memory can't take
//   patch.m     sending the old functions to the new ones
//   erase.m     letting `body` become any view (RELOAD=1 only)
//   redraw.m    drawing the app again
//
// `simrun reload` calls SRReload through a script (objc.send), so there is no protocol of its own.
//
// Env: RELOAD (started for reloading: `simrun run --reload`), RELOAD_VERBOSE (log timings to stderr).
#import "app.h"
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

static NSString *SourceOf(const SRLinkedObject *object) {
  return object->directory && object->file ? [@(object->directory) stringByAppendingPathComponent:@(object->file)] : nil;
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

static void CompareVariables(SRObject *old, SRObject *new, SRChanges *changes) {
  EachDefined(new, ^(const struct nlist_64 *accessor, const char *name, BOOL text) {
    if (!text || !SRSymbolIs(name, "vau")) {
      return;
    }
    NSString *token = nil, *storage = nil;
    uint32_t count;
    const struct relocation_info *relocations = [new relocationsOf:accessor count:&count];
    for (uint32_t i = 0; i < count; i++) {
      const char *target = relocations[i].r_extern ? [new nameOf:&new->_symbols[relocations[i].r_symbolnum]] : "";
      if (SRSymbolIs(target, "_Wz")) {
        token = @(target);
      } else if (SRSymbolIs(target, "vpZ") || SRSymbolIs(target, "vp")) {
        storage = @(target);
      }
    }
    const struct nlist_64 *before = storage ? [old symbolNamed:storage.UTF8String] : NULL, *after = storage ? [new symbolNamed:storage.UTF8String] : NULL;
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
// Whether an object file defines one of `names`, or else refers to one that it doesn't define.
static BOOL Mentions(NSString *path, NSArray<NSString *> *names, BOOL defining) {
  NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedAlways error:nil];
  const struct mach_header_64 *header = data.bytes;
  if (data.length < sizeof *header || header->magic != MH_MAGIC_64) {
    return NO;
  }
  const struct load_command *command = (const void *)(header + 1);
  const struct symtab_command *table = NULL;
  for (uint32_t i = 0; i < header->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
    table = command->cmd == LC_SYMTAB ? (const void *)command : table;
  }
  for (NSString *name in table ? names : @[]) {
    const char *text = name.UTF8String, *strings = (const char *)header + table->stroff;
    const char *found = memmem(strings, table->strsize, text, strlen(text) + 1);
    const struct nlist_64 *symbols = (const void *)((const char *)header + table->symoff);
    for (uint32_t i = 0; found && i < table->nsyms; i++) {
      if (!(symbols[i].n_type & N_STAB) && ((symbols[i].n_type & N_TYPE) == (defining ? N_SECT : N_UNDF)) && !strcmp(strings + symbols[i].n_un.n_strx, text)) {
        return YES;
      }
    }
  }
  return NO;
}

static NSArray<NSString *> *ObjectsNaming(NSArray<NSString *> *names, NSSet<NSString *> *except, BOOL defining) {
  NSMutableOrderedSet<NSString *> *paths = [NSMutableOrderedSet orderedSet];
  NSMutableSet<NSString *> *directories = [NSMutableSet set];
  size_t count;
  const SRLinkedObject *linked = SRLinkedObjects(&count);
  for (size_t i = 0; i < count; i++) {
    NSString *source = SourceOf(&linked[i]);
    [paths addObject:(source ? gLoaded[source] : nil) ?: @(linked[i].path)];
    if (defining) {   // one that nothing used isn't in the debug map, but is next to those that were
      [directories addObject:@(linked[i].path).stringByDeletingLastPathComponent];
    }
  }
  for (NSString *directory in directories) {
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
      if ([file.pathExtension isEqualToString:@"o"]) {
        [paths addObject:[directory stringByAppendingPathComponent:file]];
      }
    }
  }
  NSMutableArray<NSString *> *found = [NSMutableArray array];
  for (NSString *path in paths) {
    if ([except containsObject:path] || ![path hasSuffix:@".o"]) {
      continue;
    }
    @autoreleasepool {
      if (Mentions(path, names, defining)) {
        [found addObject:path];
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

static BOOL IsBody(NSString *opaque) {
  return [opaque containsString:@"4bodyQrvp"] || [opaque containsString:@"4body7contentQr"] || [opaque containsString:@"8makeBody13configurationQr"];
}

static NSUInteger Commit(SRLink *link, NSSet<NSString *> *closures, NSMutableSet<Class> *classes, NSMutableArray<NSString *> *missed, NSError **error) {
  static NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *sameContext;   // the versions of a closure that can be the newest
  sameContext = sameContext ?: [NSMutableDictionary dictionary];
  SRPatch *patch = [[SRPatch alloc] init];
  NSUInteger redirected = 0;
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
        NSArray<NSNumber *> *reachable = CanRedirect(name) ? nil : sameContext[function] ?: old ? @[ @(old->addr) ] : @[];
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
        if (old) {
          SREraseUpdate(old->addr, new);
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

static NSDictionary *Load(NSDictionary *request) {
  double started = Now();
  if (!SRSymbolsLoad()) {
    return @{ @"error" : @"the app has no debug symbols: build it for debugging" };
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

  NSMutableSet<NSString *> *paths = [NSMutableSet setWithArray:[objects valueForKey:@"path"]];
  SRLink *link = nil;
  for (int attempt = 0;; attempt++) {
    link = [[SRLink alloc] initWithObjects:objects];
    link.fresh = changes.fresh;
    NSString *error = [link link];
    if (error) {
      [link unmap];
      return @{ @"error" : error };
    }
    if (!link.unresolved.count) {
      break;
    }
    [link unmap];
    if (LoadLibraries(objects)) {
      continue;
    }
    NSArray<NSString *> *found = attempt < 8 ? ObjectsNaming(link.unresolved.array, paths, YES) : @[];
    if (!found.count) {
      return @{ @"unresolved" : link.unresolved.array };
    }
    for (NSString *path in found) {
      SRObject *object = [[SRObject alloc] initWithPath:path];
      object.support = YES;
      [objects addObject:object];
      [paths addObject:path];
    }
  }
  double linked = Now();

  NSArray<NSDictionary *> *differences = SRIncompatibilities(link);
  if (Blocking(differences).count) {
    [link unmap];
    return @{ @"incompatible" : Blocking(differences) };
  }
  // code in other files that has the type behind a `some View` built in is loaded again, to see the new one
  NSMutableArray<NSString *> *opaque = [NSMutableArray array];
  for (NSDictionary *difference in differences) {
    if (!IsBody(difference[@"symbol"])) {
      [opaque addObject:difference[@"symbol"]];
    }
  }
  NSArray<NSString *> *again = opaque.count && ![request[@"complete"] boolValue] ? ObjectsNaming(opaque, paths, NO) : @[];
  if (again.count) {
    [link unmap];
    return @{ @"again" : again };
  }
  // code in files that weren't compiled again but use what is gone, a function that has got a default argument say
  NSMutableArray<NSString *> *dependents = [NSMutableArray array];
  if (changes.gone.count) {
    size_t count;
    const SRLinkedObject *linkedObjects = SRLinkedObjects(&count);
    NSSet<NSString *> *users = [NSSet setWithArray:ObjectsNaming(changes.gone, paths, NO)];
    for (size_t i = 0; i < count; i++) {
      NSString *source = SourceOf(&linkedObjects[i]);
      if (source && [users containsObject:gLoaded[source] ?: @(linkedObjects[i].path)] && ![[request[@"objects"] valueForKey:@"source"] containsObject:source]) {
        [dependents addObject:source];
      }
    }
  }
  if (dependents.count) {
    [link unmap];
    return @{ @"dependents" : dependents };
  }
  double checked = Now();

  NSMutableSet<Class> *classes = [NSMutableSet set];
  NSMutableArray<NSString *> *missed = [NSMutableArray array];
  NSError *error = nil;
  NSUInteger redirected = Commit(link, changes.closures, classes, missed, &error);
  if (error) {
    return @{ @"error" : @"cannot change the app's code in memory; relaunch it" };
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
    @"fresh" : changes.fresh.allObjects,
    @"compared" : @(compared),
    @"missed" : missed,
  };
}

@implementation SRReload
+ (NSString *)json:(NSDictionary *)value {
  return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:value options:0 error:nil] encoding:NSUTF8StringEncoding];
}

// The files the app was built from, and what has been loaded for them since.
+ (NSString *)info {
  if (!SRSymbolsLoad()) {
    return [self json:@{ @"error" : @"the app has no debug symbols: build it for debugging" }];
  }
  NSMutableArray *files = [NSMutableArray array];
  size_t count;
  const SRLinkedObject *linked = SRLinkedObjects(&count);
  for (size_t i = 0; i < count; i++) {
    NSString *source = SourceOf(&linked[i]);
    if (source && !strstr(linked[i].path, ".a(")) {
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
    @"bundle" : NSBundle.mainBundle.bundlePath,
    @"started" : @(NSDate.date.timeIntervalSince1970 - NSProcessInfo.processInfo.systemUptime + gStarted),
  }];
}

+ (NSString *)load:(NSString *)request {
  NSDictionary *value = [NSJSONSerialization JSONObjectWithData:[request dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  return [self json:Load(value)];
}
@end

void SRReloadStart(void) {
  gStarted = NSProcessInfo.processInfo.systemUptime;
  if (getenv("RELOAD") && !SRIsWatch()) {
    double started = Now();
    SREraseBodies();
    gErasing = YES;
    if (getenv("RELOAD_VERBOSE")) {
      fprintf(stderr, "[reload] views' bodies erased in %.1f ms\n", Now() - started);
    }
  }
}
