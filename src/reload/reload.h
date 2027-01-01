// reload — replaces Swift and Objective-C code in the running app with newly compiled object files (hot-reload.md).
#pragma once
#import <Foundation/Foundation.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach-o/reloc.h>

#pragma GCC visibility push(hidden)

void SRReloadStart(void);

// ---- symbols.m: every symbol of the app's own images, private ones included, and of what was loaded since
typedef struct SRSymbol {
  const char *name;
  uintptr_t addr;
  int32_t next;    // the next entry with this hash; newer entries come first
  uint32_t hash;
  bool text;
  bool external, retired;
} SRSymbol;

// An object file the app was linked from, by its debug map.
typedef struct {
  const char *path, *directory, *file;
  uintptr_t textStart, textEnd;
} SRLinkedObject;

NSString *SRBuiltApp(void);   // the bundle whose copy may run here
BOOL SRSymbolsLoad(void);   // NO: the app has no symbol table
const SRSymbol *SRSymbolFind(const char *name);
const SRSymbol *SRSymbolNext(const SRSymbol *symbol);
void SRSymbolAdd(const char *name, uintptr_t addr, bool text, bool external);
const char *SRSymbolNameAt(uintptr_t addr);
void SRSymbolRetire(const char *name);   // what has the name so far isn't found any more
void SRSymbolsEach(const char *suffix, void (^visit)(const SRSymbol *symbol));   // the newest of each name
const SRLinkedObject *SRLinkedObjects(size_t *count);
void SRAppImages(void (^visit)(const struct mach_header_64 *header, intptr_t slide, const char *path));
BOOL SRImageTextRange(uintptr_t addr, uintptr_t *start, uintptr_t *end, uintptr_t *used);   // used: where the rest of the last page is empty

// ---- object.m: a relocatable Mach-O file
typedef struct {
  const struct section_64 *header;
  uint8_t *memory;   // where it is in the app; NULL: not loaded
} SRSection;

@interface SRObject : NSObject {
@public
  NSData *_data;
  const struct mach_header_64 *_header;
  SRSection *_sections;
  uint32_t _sectionCount;
  const struct nlist_64 *_symbols;
  uint32_t _symbolCount;
  const char *_strings;
}
@property (nonatomic, readonly) NSString *path;
@property (nonatomic) BOOL support;   // only adds what the app doesn't have
- (instancetype)initWithPath:(NSString *)path;
- (const char *)nameOf:(const struct nlist_64 *)symbol;
- (const struct nlist_64 *)symbolNamed:(const char *)name;
- (uint64_t)endOf:(const struct nlist_64 *)symbol;   // where the next symbol starts, alternate entries aside
- (BOOL)isText:(const struct nlist_64 *)symbol;
- (uint8_t *)loaded:(const struct nlist_64 *)symbol;
- (const struct relocation_info *)relocationsOf:(const struct nlist_64 *)symbol count:(uint32_t *)count;
- (NSArray<NSString *> *)linkerOptions;
@end

BOOL SRSymbolIs(const char *name, const char *suffix);
BOOL SRSameSymbol(SRObject *a, const struct nlist_64 *x, SRObject *b, const struct nlist_64 *y);

// ---- link.m: puts object files into the app's memory, bound to the types and variables the app already has
@interface SRLink : NSObject
@property (nonatomic, readonly) NSArray<SRObject *> *objects;
@property (nonatomic, readonly) NSMutableOrderedSet<NSString *> *unresolved;
@property (nonatomic) NSSet<NSString *> *fresh;   // variables that start over with their new initial value
- (instancetype)initWithObjects:(NSArray<SRObject *> *)objects;
- (NSString *)link;   // an error, or nil
- (BOOL)contains:(uintptr_t)addr;
- (BOOL)bindsToApp:(const struct nlist_64 *)symbol of:(SRObject *)object;
- (void)registerTypes;
- (void)retainMemory;   // unmap does nothing
- (void)unmap;
@end

// ---- patch.m: changing code and constants in place
void *SRAllocate(size_t size);
void SRDeallocate(void *memory, size_t size);
@interface SRPatch : NSObject
- (void)write:(const void *)bytes length:(size_t)length at:(uintptr_t)addr;
- (BOOL)redirect:(uintptr_t)from to:(uintptr_t)to;   // NO: no way to put a branch there
- (BOOL)apply;
@end

// ---- compat.m: what new code expects of the types in memory
NSArray<NSDictionary *> *SRIncompatibilities(SRLink *link);
void SRUpdateClasses(SRLink *link, SRPatch *patch);

// ---- erase.m: gives every view of the app the body type AnyView, so that a body can become any other view
void SREraseBodies(void);
BOOL SREraseUpdate(uintptr_t conformance, uintptr_t replacement);   // NO: not an erased conformance
BOOL SREraseCovers(uintptr_t conformance);
void SREraseNew(uintptr_t conformance, SRPatch *patch);   // of a type that came with a reload
BOOL SREraseIsView(uintptr_t descriptor);                 // a view, modifier or style of the app

// ---- renew.m: views whose stored properties changed. New code gets a new type of that name, and so do the views that
// hold one; what is on the screen is replaced, and with it their own state
void SRRenewNone(void);
NSString *SRRenew(NSSet<NSString *> *descriptors);   // by symbol, and what holds them; or why it can't be done
NSArray<NSString *> *SRRenewed(void);                // symbols of their descriptors
BOOL SRIsRenewed(uintptr_t descriptor);
BOOL SRInvolvesRenewed(const char *symbol);
BOOL SRInvolvesOpaque(const char *symbol, NSArray<NSString *> *descriptors);   // the `some View` of one of these

// ---- redraw.m
NSUInteger SRRedraw(NSSet<Class> *changed);
BOOL SRIsOfTheApp(id object);   // of a class of the app's, or of a subclass
BOOL SRHostsSwiftUI(id view);   // it draws its graph again only when it lays out
// uikit.m, appkit.m: has the app's own views draw again; `injected` gets each view and controller
void SRRedrawWindows(NSSet<Class> *changed, void (^injected)(id));

#pragma GCC visibility pop
