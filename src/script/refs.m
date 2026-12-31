// refs.m — the names under which a script finds an element again: "e12", for as long as the element lives.
#include "script.h"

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

BOOL SRAdoptRef(NSString *ref, NSString *old) {
  id e = SRElementFor(ref);
  if (!e || SRElementFor(old)) {
    return NO;
  }
  [gElementOf removeObjectForKey:ref];
  [gElementOf setObject:e forKey:old];
  [gRefOf setObject:old forKey:e];
  return YES;
}
