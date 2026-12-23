// storekitd.dylib — loaded into the runtime's own storekitd (simns inserts it: SIMNS_DAEMON_INSERT), with
// xpcservices.dylib. It answers what storekitd asks LaunchServices when it tests purchases (docs/system.md): the record
// of an app, from its bundle, whose path the app leaves in Library/SimRun/Apps (app/system/installed.m).
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "common.h"

#define LOG(fmt, ...) fprintf(stderr, "[storekitd.dylib] " fmt "\n", ##__VA_ARGS__)

static id Record(NSString *identifier) {
  static NSMutableDictionary<NSDictionary *, id> *records;
  NSString *file = [@(getenv("HOME")) stringByAppendingPathComponent:[@"Library/SimRun/Apps" stringByAppendingPathComponent:identifier ?: @""]];
  NSDictionary *app = [NSDictionary dictionaryWithContentsOfFile:file];
  NSBundle *bundle = app ? [NSBundle bundleWithPath:app[@"path"]] : nil;
  if (!bundle) {
    LOG("no app %s", identifier.UTF8String);
    return nil;
  }
  @synchronized(NSBundle.class) {
    if (!records) {
      records = [NSMutableDictionary dictionary];
    }
    if (!records[app]) {
      records[app] = SRApplicationRecord(bundle, [NSURL fileURLWithPath:app[@"container"] isDirectory:YES],
                                         [[NSUUID alloc] initWithUUIDString:app[@"vendor"]]);
    }
    return records[app];
  }
}

static void Swizzle(Class class, const char *sel, id block) {
  Method m = class_getInstanceMethod(class, sel_registerName(sel));
  if (!m) {
    LOG("%s has no %s", class_getName(class), sel);
    return;
  }
  method_setImplementation(m, imp_implementationWithBlock(block));
}

__attribute__((constructor)) static void Init(void) {
  if (SRProcessRole() != SRRoleApp) {
    return;
  }
  Swizzle(object_getClass(objc_getClass("LSBundleRecord")), "bundleRecordWithBundleIdentifier:allowPlaceholder:error:",
    ^id(id class, NSString *identifier, BOOL placeholder, NSError **error) {
      return Record(identifier);
    });
  Swizzle(NSXPCConnection.class, "sk_getTaskAllowed", ^BOOL(id connection) {   // iOS 26 tests no app that isn't signed so
    return YES;
  });
  // inits: they take the caller's reference to self, and give one to what they return
  const void *(^replace)(const void *, id) = ^const void *(const void *unused, id record) {
    CFBridgingRelease(unused);
    return record ? CFBridgingRetain(record) : NULL;
  };
  Class application = objc_getClass("LSApplicationRecord");
  Swizzle(application, "initWithBundleIdentifier:allowPlaceholder:error:",
    ^const void *(const void *self, NSString *identifier, BOOL placeholder, NSError **error) {
      return replace(self, Record(identifier));
    });
  Swizzle(application, "initWithURL:allowPlaceholder:error:",
    ^const void *(const void *self, NSURL *url, BOOL placeholder, NSError **error) {
      return replace(self, Record([NSBundle bundleWithURL:url].bundleIdentifier));
    });
}
