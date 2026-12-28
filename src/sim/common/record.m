// record — a stand-in for an app's record in LaunchServices, which there is none of without lsd (common.h).
//
// It is an LSApplicationRecord built from the Info.plist, whose other getters answer nil or 0 instead of reading lsd's
// database (a half-made record traps "__LSRECORD_IS_CRASHING_DUE_TO_A_CALLER_BUG__").
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "common.h"

static char kBundle, kContainer, kVendor;
static NSBundle *RecordBundle(id self) {
  return objc_getAssociatedObject(self, &kBundle);
}
static id RecordNil(id self, SEL _cmd) {
  return nil;
}
static unsigned long long RecordZero(id self, SEL _cmd) {
  return 0;
}
static id RecordURL(id self, SEL _cmd) {
  return RecordBundle(self).bundleURL;
}
static id RecordExecutableURL(id self, SEL _cmd) {
  return RecordBundle(self).executableURL;
}
static id RecordDataContainerURL(id self, SEL _cmd) {
  return objc_getAssociatedObject(self, &kContainer);
}
static id RecordVendor(id self, SEL _cmd) {
  return objc_getAssociatedObject(self, &kVendor);
}
static id RecordBundleIdentifier(id self, SEL _cmd) {
  return RecordBundle(self).bundleIdentifier;
}
static id RecordBundleVersion(id self, SEL _cmd) {
  return [RecordBundle(self) objectForInfoDictionaryKey:@"CFBundleVersion"];
}
static id RecordShortVersion(id self, SEL _cmd) {
  return [RecordBundle(self) objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
}
static id RecordLocalizedName(id self, SEL _cmd) {
  NSBundle *b = RecordBundle(self);
  id name = [b objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [b objectForInfoDictionaryKey:@"CFBundleName"];
  return name ?: b.bundleIdentifier;
}

static id RecordLocalizedNameFor(id self, SEL _cmd, NSArray *localizations) {
  return RecordLocalizedName(self, _cmd);
}

Class SRStubRecordClass(Class base, const char *name) {
  Class fake = objc_allocateClassPair(base, name, 0);
  for (Class c = base; c && c != NSObject.class; c = class_getSuperclass(c)) {
    unsigned n;
    Method *ms = class_copyMethodList(c, &n);
    for (unsigned i = 0; i < n; i++) {
      const char *name = sel_getName(method_getName(ms[i]));
      if (strchr(name, ':') || name[0] == '_' || name[0] == '.' || !strncmp(name, "sk_", 3) || !strcmp(name, "dealloc")) {
        continue;
      }
      char rt[64];
      method_getReturnType(ms[i], rt, sizeof rt);
      if (rt[0] == '@') {
        class_addMethod(fake, method_getName(ms[i]), (IMP)RecordNil, "@@:");
      } else if (strchr("cCsSiIlLqQB", rt[0])) {
        class_addMethod(fake, method_getName(ms[i]), (IMP)RecordZero, "Q@:");
      }
    }
    free(ms);
  }
  return fake;
}

static Class RecordClass(void) {
  Class base = objc_getClass("LSApplicationRecord");
  if (!base) {
    return nil;
  }
  Class fake = SRStubRecordClass(base, "SRApplicationRecord");
  // what is read of it, from the Info.plist
  class_replaceMethod(fake, sel_registerName("URL"), (IMP)RecordURL, "@@:");
  class_replaceMethod(fake, sel_registerName("executableURL"), (IMP)RecordExecutableURL, "@@:");
  class_replaceMethod(fake, sel_registerName("dataContainerURL"), (IMP)RecordDataContainerURL, "@@:");
  class_replaceMethod(fake, sel_registerName("deviceIdentifierForVendor"), (IMP)RecordVendor, "@@:");
  class_replaceMethod(fake, sel_registerName("bundleIdentifier"), (IMP)RecordBundleIdentifier, "@@:");
  class_replaceMethod(fake, sel_registerName("bundleVersion"), (IMP)RecordBundleVersion, "@@:");
  class_replaceMethod(fake, sel_registerName("exactBundleVersion"), (IMP)RecordBundleVersion, "@@:");
  class_replaceMethod(fake, sel_registerName("shortVersionString"), (IMP)RecordShortVersion, "@@:");
  class_replaceMethod(fake, sel_registerName("localizedName"), (IMP)RecordLocalizedName, "@@:");
  class_replaceMethod(fake, sel_registerName("localizedNameWithPreferredLocalizations:"), (IMP)RecordLocalizedNameFor, "@@:@");
  objc_registerClassPair(fake);
  return fake;
}

id SRApplicationRecord(NSBundle *bundle, NSURL *container, NSUUID *vendor) {
  static Class class;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    class = RecordClass();
  });
  id record = class ? class_createInstance(class, 0) : nil;
  if (record) {
    objc_setAssociatedObject(record, &kBundle, bundle, OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject(record, &kContainer, container, OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject(record, &kVendor, vendor, OBJC_ASSOCIATION_RETAIN);
    CFRetain((__bridge CFTypeRef)record);   // never freed: its dealloc would close a database it hasn't opened
  }
  return record;
}
