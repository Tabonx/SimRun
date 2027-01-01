// hook.h — finds a method of the system that SkyRoom replaces. One that is gone, or that passes its arguments another way
// than the replacement takes them, is left alone and told in the file SKYROOM_MISFITS, for `skyroom run` and `skyroom status`.
#pragma once
#import <Foundation/Foundation.h>
#include <objc/runtime.h>

extern const char *_Block_signature(void *block);

static inline NSString *SRPassedAs(const char *type) {
  type += strspn(type, "rnNoORVA");
  if (strchr("vfd", *type)) {
    return [NSString stringWithFormat:@"%c", *type];
  }
  NSUInteger size = 0;
  NSGetSizeAndAlignment(type, &size, NULL);
  return [NSString stringWithFormat:*type == '{' ? @"{%lu}" : @"%lu", size];
}

static inline void SRNoHook(Class class, SEL selector, const char *types) {
  NSArray<NSString *> *source = [@__BASE_FILE__ stringByDeletingPathExtension].pathComponents;
  NSString *part = [[source subarrayWithRange:NSMakeRange(source.count - 2, 2)] componentsJoinedByString:@"/"];
  NSString *line = [NSString stringWithFormat:@"%@: %c[%s %s] %s%s\n", part, class_isMetaClass(class) ? '+' : '-', class ? class_getName(class) : "?",
                                              sel_getName(selector), types ? "is now " : "is missing", types ?: ""];
  const char *path = getenv("SKYROOM_MISFITS");
  if (path && [[NSString stringWithContentsOfFile:@(path) encoding:NSUTF8StringEncoding error:NULL] containsString:line]) {
    return;
  }
  FILE *file = path ? fopen(path, "a") : NULL;
  fputs(line.UTF8String, file ?: stderr);
  if (file) {
    fclose(file);
  }
}

// `types`: the replacement's, which may leave out arguments at the end. A block's are SRBlockTypes.
static inline Method SRMethod(Class class, SEL selector, const char *types) {
  Method m = class_getInstanceMethod(class, selector);
  if (m) {
    NSMethodSignature *its = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(m)], *ours = [NSMethodSignature signatureWithObjCTypes:types];
    BOOL same = ours.numberOfArguments <= its.numberOfArguments &&
                (*its.methodReturnType == 'v' || [SRPassedAs(its.methodReturnType) isEqual:SRPassedAs(ours.methodReturnType)]);
    for (NSUInteger i = 2; same && i < ours.numberOfArguments; i++) {
      same = [SRPassedAs([its getArgumentTypeAtIndex:i]) isEqual:SRPassedAs([ours getArgumentTypeAtIndex:i])];
    }
    if (same) {
      return m;
    }
  }
  SRNoHook(class, selector, m ? method_getTypeEncoding(m) : NULL);
  return NULL;
}
static inline const char *SRBlockTypes(id block) {
  return _Block_signature((__bridge void *)block);
}
// Save through the block's __block storage before another thread can enter the replacement.
#define SRReplace(cls, sel, ...) SRInstall(cls, sel, nil, __VA_ARGS__)
#define SRSave(original) ^(IMP imp) { original = (void *)imp; }
#define SRForward(cls, sel, name, type, ...) \
  __block __typeof__(type) name; \
  SRInstall(cls, sel, SRSave(name), __VA_ARGS__)

static inline BOOL SRInstall(Class class, SEL selector, void (^save)(IMP), id block) {
  Method m = SRMethod(class, selector, SRBlockTypes(block));
  if (save) {
    save(m ? method_getImplementation(m) : NULL);
  }
  if (!m) {
    return NO;
  }
  class_replaceMethod(class, selector, imp_implementationWithBlock(block), method_getTypeEncoding(m));
  return YES;
}
