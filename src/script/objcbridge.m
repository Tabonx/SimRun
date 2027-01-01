// objcbridge.m — sending Objective-C messages from JS (the `objc` global, js/app.js).
//
// Objects travel as JavaScriptCore's wrappers: an object returned by one call can be the target or an argument of the
// next. Arguments and return values are converted by the method's type encoding: objects (NSString/NSNumber/
// NSArray/NSDictionary become JS values), classes, selectors (as strings), booleans, numbers, CGPoint, CGSize and
// CGRect ({x, y}, {width, height}, {x, y, width, height}), and other structs of doubles: an encoding doesn't name their
// fields, so they are an array of them in their order.
#import <objc/runtime.h>
#include "script.h"

static const char *SRSkipQualifiers(const char *t) {
  while (*t && strchr("rnNoORV", *t)) {
    t++;
  }
  return t;
}

// Where the encoding of a struct of doubles ends, NULL if it has anything else in it. Adds the number of them to `count`.
static const char *SRCountDoubles(const char *t, NSUInteger *count) {
  if (*t == 'd') {
    *count += 1;
    return t + 1;
  }
  t += strcspn(t, "=}");
  if (*t != '=') {
    return NULL;
  }
  for (t++; *t != '}';) {
    if ((*t != 'd' && *t != '{') || !(t = SRCountDoubles(t, count))) {
      return NULL;
    }
  }
  return t + 1;
}
static BOOL SRIs(const char *t, const char *name) {
  return !strncmp(t + 1, name, strlen(name)) && t[1 + strlen(name)] == '=';
}
static const char *SRFields(const char *t) {
  return strchr(t, '=') + 1;
}

// The fields of a struct that is an object for a script, in the order of its doubles; nil: it is an array.
static NSArray<NSString *> *SRNames(const char *t) {
  return SRIs(t, "CGPoint") ? @[ @"x", @"y" ] : SRIs(t, "CGSize") ? @[ @"width", @"height" ] : SRIs(t, "CGRect") ? @[ @"x", @"y", @"width", @"height" ] : nil;
}

// Puts a value of a script's into the doubles of a struct. Returns what is wrong with it, or nil.
static NSString *SRPutDoubles(const char *t, JSValue *v, double *to) {
  if (*t == 'd') {
    *to = [v toDouble];
    return v.isNumber ? nil : [NSString stringWithFormat:@"%@ isn't a number", [v toString]];
  }
  NSArray<NSString *> *names = SRNames(t);
  for (NSString *name in names) {
    JSValue *field = v.isObject ? v[name] : nil;
    if (!field.isNumber) {
      return [NSString stringWithFormat:@"%.*s is { %@ }, all of them numbers", (int)strcspn(t + 1, "="), t + 1, [names componentsJoinedByString:@", "]];
    }
    *to++ = field.toDouble;
  }
  if (names) {
    return nil;
  }
  NSUInteger given = v.isArray ? [v[@"length"] toUInt32] : 0, fields = 0;
  NSString *wrong = nil;
  const char *f = SRFields(t);
  for (; *f != '}'; fields++) {
    NSUInteger count = 0;
    const char *next = SRCountDoubles(f, &count);
    wrong = wrong ?: fields < given ? SRPutDoubles(f, v[fields], to) : nil;
    to += count;
    f = next;
  }
  return given == fields ? wrong : [NSString stringWithFormat:@"%.*s is an array of its %lu fields", (int)(f + 1 - t), t, (unsigned long)fields];
}
static JSValue *SRTakeDoubles(const char *t, double *from, JSContext *c) {
  Class V = SRJSValueClass();
  if (*t == 'd') {
    return [V valueWithDouble:*from inContext:c];
  }
  NSArray<NSString *> *names = SRNames(t);
  if (names) {
    JSValue *object = [V valueWithNewObjectInContext:c];
    for (NSString *name in names) {
      object[name] = @(*from++);
    }
    return object;
  }
  JSValue *fields = [V valueWithNewArrayInContext:c];
  NSUInteger i = 0;
  for (const char *f = SRFields(t); *f != '}'; i++) {
    NSUInteger count = 0;
    const char *next = SRCountDoubles(f, &count);
    fields[i] = SRTakeDoubles(f, from, c);
    from += count;
    f = next;
  }
  return fields;
}

// What is wrong with the argument, or nil.
static NSString *SRSetArg(NSInvocation *inv, NSUInteger i, JSValue *v) {
  const char *t = SRSkipQualifiers([inv.methodSignature getArgumentTypeAtIndex:i]);
  switch (*t) {
    case '@':
      case '#': {
        __unsafe_unretained id o = v.isNull || v.isUndefined ? nil : [v toObject];
        [inv setArgument:&o atIndex:i];
        return nil;
      }
    case ':': {
      SEL s = NSSelectorFromString([v toString]);
      [inv setArgument:&s atIndex:i];
      return nil;
    }
    case 'B': {
      bool b = [v toBool];
      [inv setArgument:&b atIndex:i];
      return nil;
    }
    case 'c':
      case 'C': {
        char c = (char)[v toInt32];
        [inv setArgument:&c atIndex:i];
        return nil;
      }
    case 's':
      case 'S': {
        short s = (short)[v toInt32];
        [inv setArgument:&s atIndex:i];
        return nil;
      }
    case 'i':
      case 'I': {
        int n = [v toInt32];
        [inv setArgument:&n atIndex:i];
        return nil;
      }
    case 'l':
      case 'L':
        case 'q':
          case 'Q': {
            long long n = (long long)[v toDouble];
            [inv setArgument:&n atIndex:i];
            return nil;
          }
    case 'f': {
      float f = (float)[v toDouble];
      [inv setArgument:&f atIndex:i];
      return nil;
    }
    case 'd': {
      double d = [v toDouble];
      [inv setArgument:&d atIndex:i];
      return nil;
    }
    case '{': {
      NSUInteger count = 0;
      if (SRCountDoubles(t, &count) && count) {
        double doubles[count];
        NSString *wrong = SRPutDoubles(t, v, doubles);
        [inv setArgument:doubles atIndex:i];
        return wrong;
      }
    }
  }
  return [NSString stringWithFormat:@"unsupported argument type %s", t];
}

static JSValue *SRReturnValue(NSInvocation *inv, JSContext *c) {
  Class V = SRJSValueClass();
  const char *t = SRSkipQualifiers(inv.methodSignature.methodReturnType);
  #define RET(type) ({ type x; [inv getReturnValue:&x]; x; })
  switch (*t) {
    case 'v':
      return [V valueWithUndefinedInContext:c];
    case '@':
      case '#': {
        __unsafe_unretained id o = nil;
        [inv getReturnValue:&o];
        return o ? SRToJS(o) : [V valueWithNullInContext:c];
      }
    case ':':
      return [V valueWithObject:NSStringFromSelector(RET(SEL)) inContext:c];
    case 'B':
      return [V valueWithBool:RET(bool) inContext:c];
    case 'c':
      return [V valueWithInt32:RET(signed char) inContext:c];
    case 'C':
      return [V valueWithUInt32:RET(unsigned char) inContext:c];
    case 's':
      return [V valueWithInt32:RET(short) inContext:c];
    case 'S':
      return [V valueWithUInt32:RET(unsigned short) inContext:c];
    case 'i':
      return [V valueWithInt32:RET(int) inContext:c];
    case 'I':
      return [V valueWithUInt32:RET(unsigned) inContext:c];
    case 'l':
      case 'q':
        return [V valueWithDouble:(double)RET(long long) inContext:c];
    case 'L':
      case 'Q':
        return [V valueWithDouble:(double)RET(unsigned long long) inContext:c];
    case 'f':
      return [V valueWithDouble:RET(float) inContext:c];
    case 'd':
      return [V valueWithDouble:RET(double) inContext:c];
    case '{': {
      NSUInteger count = 0;
      if (SRCountDoubles(t, &count) && count) {
        double doubles[count];
        [inv getReturnValue:doubles];
        return SRTakeDoubles(t, doubles, c);
      }
    }
  }
  #undef RET
  return SRThrow([NSString stringWithFormat:@"objc.send: unsupported return type %s", t]);
}

// send(target, "selector:with:", ...args): target is an object from an earlier call, or a class name.
static JSValue *SRSend(void) {
  NSArray<JSValue *> *a = SRCurrentArguments();
  if (a.count < 2) {
    return SRThrow(@"objc.send(target, selector, ...args)");
  }
  id target = a[0].isString ? NSClassFromString([a[0] toString]) : [a[0] toObject];
  if (!target) {
    return SRThrow([NSString stringWithFormat:@"objc.send: no class or object %@", [a[0] toString]]);
  }
  SEL sel = NSSelectorFromString([a[1] toString]);
  NSMethodSignature *sig = [target methodSignatureForSelector:sel];
  if (!sig) {
    return SRThrow([NSString stringWithFormat:@"objc.send: %@ doesn't respond to %@", [target class], [a[1] toString]]);
  }
  if (a.count - 2 != sig.numberOfArguments - 2) {
    return SRThrow([NSString stringWithFormat:@"objc.send: %@ takes %lu arguments", [a[1] toString], (unsigned long)sig.numberOfArguments - 2]);
  }
  NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
  inv.target = target;
  inv.selector = sel;
  for (NSUInteger i = 2; i < sig.numberOfArguments; i++) {
    NSString *wrong = SRSetArg(inv, i, a[i]);
    if (wrong) {
      return SRThrow([@"objc.send: " stringByAppendingString:wrong]);
    }
  }
  @try {
    [inv invoke];
  } @catch (id e) {
    return SRThrow([NSString stringWithFormat:@"objc.send: %@ threw %@", [a[1] toString], e]);
  }
  if (SRScriptRunning().cancelRequested) {
    return SRThrow(@"objc.send: the script was stopped meanwhile");
  }
  return SRReturnValue(inv, SRCurrentContext());
}

void SRInstallObjCBindings(JSValue *native) {
  Class V = SRJSValueClass();
  JSValue *o = [V valueWithNewObjectInContext:native.context];
  o[@"send"] = ^JSValue *(void) {
    return SRSend();
  };
  o[@"cls"] = ^JSValue *(NSString *name) {
    Class k = NSClassFromString(name);
    return k ? SRToJS(k) : [V valueWithNullInContext:SRCurrentContext()];
  };
  // describe(object): its -description; null for JS values (objects and arrays convert to NSDictionary and NSArray)
  o[@"describe"] = ^NSString *(JSValue *v) {
    id obj = [v toObject];
    return !obj || [obj isKindOfClass:NSDictionary.class] || [obj isKindOfClass:NSArray.class] ? nil : [obj description];
  };
  // methods(className, filter): "+sel" / "-sel" of the class itself (not its superclasses) containing filter.
  o[@"methods"] = ^JSValue *(NSString *name, JSValue *filter) {
    Class k = NSClassFromString(name);
    NSString *f = filter.isString ? [filter toString] : nil;
    NSMutableArray *r = [NSMutableArray array];
    for (int meta = 1; k && meta >= 0; meta--) {
      unsigned n = 0;
      Method *ms = class_copyMethodList(meta ? object_getClass(k) : k, &n);
      for (unsigned i = 0; i < n; i++) {
        NSString *s = NSStringFromSelector(method_getName(ms[i]));
        if (!f || [s rangeOfString:f options:NSCaseInsensitiveSearch].location != NSNotFound) {
          [r addObject:[(meta ? @"+" : @"-") stringByAppendingString:s]];
        }
      }
      free(ms);
    }
    return SRToJS(r);
  };
  // classes(filter): names of loaded classes containing filter.
  o[@"classes"] = ^JSValue *(NSString *f) {
    unsigned n = 0;
    Class *cs = objc_copyClassList(&n);
    NSMutableArray *r = [NSMutableArray array];
    for (unsigned i = 0; i < n; i++) {
      NSString *s = NSStringFromClass(cs[i]);   // nil for one of SpringBoard's on iOS 26.5
      if (s && (!f.length || [s rangeOfString:f options:NSCaseInsensitiveSearch].location != NSNotFound)) {
        [r addObject:s];
      }
    }
    free(cs);
    return SRToJS([r sortedArrayUsingSelector:@selector(compare:)]);
  };
  native[@"objc"] = o;
}
