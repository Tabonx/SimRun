// record — a stand-in for +[LSBundleRecord bundleRecordForCurrentProcess], which is nil without lsd: AppIntents
// finds none of the App Intents of a widget extension without it (widgets.m).
#import <Foundation/Foundation.h>
#import "hook.h"
#import <objc/runtime.h>
#import "app.h"
#import "common.h"

BOOL SRInstallApplicationRecord(void) {
  static BOOL installed;
  Class bundle = objc_getClass("LSBundleRecord");
  id record = bundle && !installed ? SRApplicationRecord(NSBundle.mainBundle, nil, nil) : nil;
  if (record) {
    installed = SRReplace(object_getClass(bundle), sel_registerName("bundleRecordForCurrentProcess"), ^id(id class) {
                  return record;
                }) != NULL;
  }
  return installed;
}
