// storekitd.dylib — loaded into the runtime's own storekitd (simns inserts it: SIMNS_DAEMON_INSERT), with
// xpcservices.dylib. It answers what storekitd asks LaunchServices when it tests purchases (docs/system.md): the record
// of an app, from its bundle, whose path the app leaves in Library/SimRun/Apps (app/system/installed.m).
// It keeps what it knows in its home: that of a data container (SIMRUN_CONTAINER, simns.c) or the one all apps share.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <sqlite3.h>
#import "common.h"

#define LOG(fmt, ...) fprintf(stderr, "[storekitd.dylib] " fmt "\n", ##__VA_ARGS__)

static id Record(NSString *identifier) {
  static NSMutableDictionary<NSDictionary *, id> *records;
  NSString *shared = @(getenv("SIMULATOR_SHARED_RESOURCES_DIRECTORY") ?: "");
  NSString *file = [shared stringByAppendingPathComponent:[@"Library/SimRun/Apps" stringByAppendingPathComponent:identifier ?: @""]];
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
      NSString *container = NSProcessInfo.processInfo.environment[@"SIMRUN_CONTAINER"] ?: app[@"container"];
      records[app] = SRApplicationRecord(bundle, [NSURL fileURLWithPath:container isDirectory:YES],
                                         [[NSUUID alloc] initWithUUIDString:app[@"vendor"]]);
    }
    return records[app];
  }
}

static IMP Swizzle(Class class, const char *sel, id block) {
  Method m = class_getInstanceMethod(class, sel_registerName(sel));
  if (!m) {
    LOG("%s has no %s", class_getName(class), sel);
    return NULL;
  }
  return method_setImplementation(m, imp_implementationWithBlock(block));
}

@interface NSObject (SROctane)
+ (id)sharedInstance;
+ (id)contextWithBundleID:(NSString *)identifier;
- (NSString *)bundleID;
@end

// iOS 26 keeps what a test session set only as long as it runs: {app: {"<call> <what>": value}} in its home
static void KeepSettings(Class manager) {
  NSString *file = [NSHomeDirectory() stringByAppendingPathComponent:@"settings.plist"];
  NSMutableDictionary<NSString *, NSDictionary *> *all = [NSMutableDictionary dictionaryWithContentsOfFile:file] ?: [NSMutableDictionary dictionary];
  void (^keep)(NSString *, NSDictionary *) = ^(NSString *app, NSDictionary *settings) {
    @synchronized(all) {
      all[app] = settings;
      [all writeToFile:file atomically:YES];
    }
  };
  for (NSString *call in @[ @"setIntegerValue:forIdentifier:withContext:", @"setStoreKitError:forCategory:bundleID:" ]) {   // one takes a context
    BOOL context = [call hasSuffix:@"withContext:"];
    __block void *(*set)(id, SEL, NSInteger, NSInteger, id) = (void *)Swizzle(manager, call.UTF8String, ^void *(id self, NSInteger value, NSInteger what, id app) {
      NSString *identifier = context ? [app bundleID] : app;
      NSMutableDictionary *settings = [NSMutableDictionary dictionaryWithDictionary:all[identifier]];
      settings[[NSString stringWithFormat:@"%@ %ld", call, what]] = @(value);
      keep(identifier, settings);
      return set(self, NSSelectorFromString(call), value, what, app);
    });
    if (!set) {
      return;
    }
    for (NSString *app in all.allKeys) {
      for (NSString *key in all[app]) {
        if ([key hasPrefix:call]) {
          set([manager sharedInstance], NSSelectorFromString(call), [all[app][key] integerValue], [key substringFromIndex:call.length + 1].integerValue,
              context ? [objc_getClass("OctaneActionContext") contextWithBundleID:app] : app);
        }
      }
    }
  }
  __block void *(*clear)(id, SEL, id) = (void *)Swizzle(manager, "clearOverridesWithContext:", ^void *(id self, id context) {
    keep([context bundleID], nil);
    return clear(self, sel_registerName("clearOverridesWithContext:"), context);
  });
}

static NSString *GroupContainer(NSString *group) {
  return [NSString pathWithComponents:@[ NSHomeDirectory(), @"Library/Group Containers", group ]];
}

// It trusts the receipts it has for some seconds, but may have ended before it heard of a refund: it asks again.
static void ForgetReceipts(void) {
  sqlite3 *db = NULL;
  NSString *file = [GroupContainer(@"group.com.apple.storekit") stringByAppendingPathComponent:@"Library/Caches/storeUser.db"];
  if (!sqlite3_open_v2(file.fileSystemRepresentation, &db, SQLITE_OPEN_READWRITE, NULL)) {
    sqlite3_exec(db, "update iap_receipts_properties_v2 set last_updated = 0", NULL, NULL, NULL);
    sqlite3_exec(db, "update iap_subscription_status_properties_v2 set last_updated = 0", NULL, NULL, NULL);
  }
  sqlite3_close(db);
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
  Swizzle(NSFileManager.class, "containerURLForSecurityApplicationGroupIdentifier:", ^NSURL *(id manager, NSString *group) {
    return [NSURL fileURLWithPath:GroupContainer(group) isDirectory:YES];
  });
  ForgetReceipts();
  if (objc_getClass("OctaneManager")) {
    KeepSettings(objc_getClass("OctaneManager"));
  }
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
