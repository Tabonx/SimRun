// record — a stand-in for +[LSBundleRecord bundleRecordForCurrentProcess], which is nil without lsd: WatchKit can't start
// an app without it (watch.m), and AppIntents finds none of the App Intents of a widget extension (system/widgets.m).
#import <Foundation/Foundation.h>
#import "hook.h"
#import <objc/runtime.h>
#import "app.h"
#import "common.h"

static id gRecord;
static id CurrentProcessRecord(id cls, SEL _cmd) {
  return gRecord;
}

BOOL SRInstallApplicationRecord(void) {
  if (gRecord) {
    return YES;
  }
  Class bundle = objc_getClass("LSBundleRecord");
  Method current = bundle ? SRMethod(object_getClass(bundle), sel_registerName("bundleRecordForCurrentProcess"), "@@:") : NULL;
  gRecord = current ? SRApplicationRecord(NSBundle.mainBundle, nil, nil) : nil;
  if (!gRecord) {
    return NO;
  }
  method_setImplementation(current, (IMP)CurrentProcessRecord);
  return YES;
}
