// refs.m — the names under which a script finds an element again: "e12", for as long as the element lives.
#include "script.h"
#include <objc/runtime.h>

static NSMapTable<id, NSString *> *gRefOf;        // element (weak) -> ref
static NSMapTable<NSString *, id> *gElementOf;    // ref -> element (weak)
static NSUInteger gLastRef;

NSString *SRRefFor(id e) {
  if (!gRefOf) {
    gRefOf = [[NSMapTable alloc] initWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                       valueOptions:NSPointerFunctionsStrongMemory capacity:64];
    gElementOf = [NSMapTable strongToWeakObjectsMapTable];
  }
  NSString *ref = [gRefOf objectForKey:e];
  if (!ref) {
    ref = [NSString stringWithFormat:@"e%lu", (unsigned long)++gLastRef];
    [gRefOf setObject:ref forKey:e];
    [gElementOf setObject:e forKey:ref];
  }
  return ref;
}

id SRElementFor(NSString *ref) {
  return [gElementOf objectForKey:ref];
}

BOOL SRMoveRef(id from, id to) {
  NSString *ref = [gRefOf objectForKey:from];
  if (!ref || [gRefOf objectForKey:to]) {
    return NO;
  }
  [gRefOf removeObjectForKey:from];
  [gRefOf setObject:ref forKey:to];
  [gElementOf setObject:to forKey:ref];
  return YES;
}

static NSMutableDictionary<NSString *, NSString *> *gRowOf;   // ref -> row
NSString *SRRefInRow(id e, NSString *row) {
  gRowOf = gRowOf ?: [NSMutableDictionary dictionary];
  NSString *ref = SRRefFor(e), *before = gRowOf[ref];
  if (before && ![before isEqual:row ?: @""]) {
    [gElementOf removeObjectForKey:ref];
    [gRefOf removeObjectForKey:e];
    ref = SRRefFor(e);
  }
  gRowOf[ref] = row ?: @"";
  return ref;
}

static char kRow;
NSString *SRRowOf(id view) {
  NSString *row = objc_getAssociatedObject(view, &kRow);
  if (!row) {
    row = NSUUID.UUID.UUIDString;
    objc_setAssociatedObject(view, &kRow, row, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return row;
}

static __weak id gSame;
void SRWatchRefills(NSString *list, NSString *method) {
  SEL sel = NSSelectorFromString(method);
  Method m = class_getInstanceMethod(NSClassFromString(list), sel);
  if (!m) {
    return;   // then the row has new refs
  }
  void *(*refill)(id, SEL, id, id) = (void *)method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^void *(id self, id view, id path) {
    BOOL knows = NO;   // that it is the same item, and not only the same place
    for (Class c = [[self valueForKey:@"dataSource"] class]; c && !knows; c = class_getSuperclass(c)) {
      knows = [NSStringFromClass(c) containsString:@"ViewDiffableDataSource"];
    }
    gSame = knows ? view : nil;
    void *answer = refill(self, sel, view, path);
    gSame = nil;
    return answer;
  }));
}

void SRWatchReuse(NSString *list, NSArray<NSString *> *methods) {
  for (NSString *name in methods) {
    SEL sel = NSSelectorFromString(name);
    Method m = class_getInstanceMethod(NSClassFromString(list), sel);
    id (*answer)(id, SEL, void *, void *, void *) = (void *)method_getImplementation(m);   // more arguments than it has do no harm
    method_setImplementation(m, imp_implementationWithBlock(^id(id self, void *a, void *b, void *c) {
      id made = answer(self, sel, a, b, c);
      id view = [made isKindOfClass:NSClassFromString(@"UIView")] ? made : [made valueForKey:@"view"];   // of an NSCollectionViewItem
      if (view && view != gSame) {
        objc_setAssociatedObject(view, &kRow, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      }
      return made;
    }));
  }
}

BOOL SRAdoptRef(NSString *ref, NSString *old) {
  id e = SRElementFor(ref);
  if (!e || SRElementFor(old)) {
    return NO;
  }
  [gElementOf removeObjectForKey:ref];
  [gElementOf setObject:e forKey:old];
  [gRefOf setObject:old forKey:e];
  gRowOf[old] = gRowOf[ref];
  return YES;
}
