// record — a stand-in for +[LSBundleRecord bundleRecordForCurrentProcess], which is nil without lsd: WatchKit can't start
// an app without it (watch.m), and AppIntents finds none of the App Intents of a widget extension (system/widgets.m).
//
// It is an LSApplicationRecord built from the Info.plist, whose other getters answer nil or 0 instead of reading lsd's
// database (a half-made record traps "__LSRECORD_IS_CRASHING_DUE_TO_A_CALLER_BUG__").
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "app.h"

static id gRecord;
static id RecordNil(id self, SEL _cmd) {
  return nil;
}
static unsigned long long RecordZero(id self, SEL _cmd) {
  return 0;
}
static unsigned RecordWatchKitApplicationType(id self, SEL _cmd) {
  return SRIsWatch() ? 1 : 0;
}
static id RecordURL(id self, SEL _cmd) {
  return NSBundle.mainBundle.bundleURL;
}
static id RecordBundleIdentifier(id self, SEL _cmd) {
  return NSBundle.mainBundle.bundleIdentifier;
}
static id RecordLocalizedName(id self, SEL _cmd) {
  NSBundle *b = NSBundle.mainBundle;
  return [b objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [b objectForInfoDictionaryKey:@"CFBundleName"];
}
static id CurrentProcessRecord(id cls, SEL _cmd) {
  return gRecord;
}

BOOL SRInstallApplicationRecord(void) {
  if (gRecord) {
    return YES;
  }
  Class base = objc_getClass("LSApplicationRecord"), bundle = objc_getClass("LSBundleRecord");
  Method current = bundle ? class_getClassMethod(bundle, sel_registerName("bundleRecordForCurrentProcess")) : NULL;
  if (!base || !current) {
    return NO;
  }
  Class fake = objc_allocateClassPair(base, "SRApplicationRecord", 0);
  // every public zero-argument getter of the record classes: nil or 0
  for (Class c = base; c && c != NSObject.class; c = class_getSuperclass(c)) {
    unsigned n;
    Method *ms = class_copyMethodList(c, &n);
    for (unsigned i = 0; i < n; i++) {
      const char *name = sel_getName(method_getName(ms[i]));
      if (strchr(name, ':') || name[0] == '_' || name[0] == '.' || !strcmp(name, "dealloc")) {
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
  // then what is read of it, from the Info.plist
  class_replaceMethod(fake, sel_registerName("watchKitApplicationType"), (IMP)RecordWatchKitApplicationType, "I@:");
  class_replaceMethod(fake, sel_registerName("URL"), (IMP)RecordURL, "@@:");
  class_replaceMethod(fake, sel_registerName("bundleIdentifier"), (IMP)RecordBundleIdentifier, "@@:");
  class_replaceMethod(fake, sel_registerName("localizedName"), (IMP)RecordLocalizedName, "@@:");
  objc_registerClassPair(fake);
  gRecord = class_createInstance(fake, 0);
  method_setImplementation(current, (IMP)CurrentProcessRecord);
  return YES;
}
