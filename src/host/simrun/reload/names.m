#import "reload.h"
#include <dlfcn.h>

NSString *SRDemangle(NSString *symbol) {
  static char *(*demangle)(const char *, size_t, char *, size_t *, uint32_t);
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    demangle = (char *(*)(const char *, size_t, char *, size_t *, uint32_t))dlsym(dlopen("/usr/lib/swift/libswiftCore.dylib", RTLD_LAZY), "swift_demangle");
  });
  const char *name = symbol.UTF8String;
  name += *name == '_';
  char *text = demangle ? demangle(name, strlen(name), NULL, NULL, 0) : NULL;
  if (!text) {
    return @(name);
  }
  NSString *result = @(text);
  free(text);
  return result;
}

static NSString *Replace(NSString *text, NSString *pattern, NSString *with) {
  return [text stringByReplacingOccurrencesOfString:pattern withString:with options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
}

static NSString *WithoutDiscriminators(NSString *name) {
  return Replace(name, @"\\(([^ ()]+) in _[0-9A-F]+\\)", @"$1");
}

NSString *SRTypeName(NSString *descriptor) {
  return WithoutDiscriminators([SRDemangle(descriptor) componentsSeparatedByString:@" for "].lastObject);
}

// The function as its source declares it; nil for what the compiler adds, and for other modules' generic code.
static NSString *Declaration(NSString *symbol, NSSet<NSString *> *modules) {
  if (![symbol hasPrefix:@"_$s"]) {
    return [symbol hasPrefix:@"-["] || [symbol hasPrefix:@"+["] ? symbol : nil;
  }
  NSString *name = WithoutDiscriminators(SRDemangle(symbol));
  name = Replace(name, @"^\\([0-9]+\\) (suspend|await) resume partial function for ", @"");
  NSRange inner = [name rangeOfString:@" in " options:NSBackwardsSearch];   // a closure: the function it is in
  if ([name containsString:@"closure #"] && inner.location != NSNotFound) {
    name = [name substringFromIndex:NSMaxRange(inner)];
  }
  BOOL isStatic = [name hasPrefix:@"static "];
  name = Replace(name, @"^static ", @"");
  NSRange extension = [name rangeOfString:@"^\\(extension in [^)]+\\):[^.]+\\." options:NSRegularExpressionSearch];
  if (extension.location != NSNotFound) {
    name = [name substringFromIndex:NSMaxRange(extension)];
  } else {
    NSRange dot = [name rangeOfString:@"."];
    if (dot.location == NSNotFound || ![modules containsObject:[name substringToIndex:dot.location]]) {
      return nil;
    }
    name = [name substringFromIndex:NSMaxRange(dot)];
  }
  name = Replace(name, @"\\.(getter|setter|modify|read|unsafeMutableAddressor)( :.*)?$", @"");
  name = Replace(name, @" (async |throws )*->.*$", @"");
  if ([name rangeOfString:@"^[^( ]+\\.init : " options:NSRegularExpressionSearch].location != NSNotFound) {
    return nil;   // a property's initial value
  }
  name = Replace(name, @"^([^( ]+) : .*$", @"$1");
  name = Replace(name, @"\\b(Swift|SwiftUI|UIKit|Foundation|CoreGraphics|__C)\\.", @"");
  if ([name rangeOfString:@"^[^(]*([$ ]|\\._)" options:NSRegularExpressionSearch].location != NSNotFound) {
    return nil;   // property wrappers' storage
  }
  return isStatic ? [@"static " stringByAppendingString:name] : name;
}

NSArray<NSString *> *SRDeclarations(NSArray<NSString *> *symbols, NSSet<NSString *> *modules) {
  NSMutableOrderedSet<NSString *> *names = [NSMutableOrderedSet orderedSet];
  for (NSString *symbol in symbols) {
    NSString *name = Declaration(symbol, modules);
    if (name) {
      [names addObject:name];
    }
  }
  return names.array;
}
