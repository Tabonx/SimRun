#import "mac.h"
#include <dlfcn.h>
#import <objc/runtime.h>

// iCloud as on a Mac where nobody is signed in to it. The sandbox keeps the app from cloudd, kvsd and the accounts, so nothing could be
// answered with the user's. CloudKit itself takes that for a server that is busy, and tells the app to try again.

enum { kNoAccount = 3, kPublicDatabase = 1, kServiceUnavailable = 6 };   // CKAccountStatus, CKDatabaseScope, CKErrorCode

@interface NSObject (CloudKitPrivate)
+ (NSError *)errorForAccountStatus:(NSInteger)status;
- (void)setAccountStatus:(NSInteger)status;
- (id)build;
- (id)database;
- (NSInteger)databaseScope;
@end

static void SignOutOfCloudKit(void) {
  dlopen("/System/Library/Frameworks/CloudKit.framework/CloudKit", RTLD_NOW);
  Class builder = NSClassFromString(@"CKAccountInfoBuilder"), error = NSClassFromString(@"CKPrettyError");
  Method account = class_getInstanceMethod(NSClassFromString(@"CKContainerImplementation"), sel_registerName("accountInfoWithCompletionHandler:"));
  Method connect = class_getInstanceMethod(NSClassFromString(@"CKXPCConnection"),
                                           sel_registerName("getContainerScopedDaemonProxyCreatorForContainerSetupInfo:exportedProxy:synchronous:completionHandler:"));
  SEL failed = sel_registerName("_handleRemoteProxyFailureWithError:");
  Method failure = class_getInstanceMethod(NSClassFromString(@"CKOperation"), failed);
  if (!builder || !account || !connect || !failure || ![error respondsToSelector:@selector(errorForAccountStatus:)]) {
    fprintf(stderr, "skyroom: CloudKit of this version of macOS isn't known, so the app hears that iCloud is unavailable, not that nobody is signed in\n");
    return;
  }
  method_setImplementation(account, imp_implementationWithBlock(^(id container, void (^done)(id info, NSError *error)) {
    id info = [builder new];
    [info setAccountStatus:kNoAccount];
    info = [info build];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      done(info, nil);
    });
  }));
  method_setImplementation(connect, imp_implementationWithBlock(^(id connection, id setup, id proxy, BOOL waits, void (^done)(id daemon, NSError *error)) {
    done(nil, [error errorForAccountStatus:kNoAccount]);
  }));
  // the public database needs no account, only cloudd
  void (*original)(id, SEL, NSError *) = (void *)method_getImplementation(failure);
  method_setImplementation(failure, imp_implementationWithBlock(^(NSObject *operation, NSError *why) {
    BOOL public = [operation respondsToSelector:@selector(database)] && [[operation database] databaseScope] == kPublicDatabase;
    original(operation, failed, public ? [NSError errorWithDomain:@"CKErrorDomain" code:kServiceUnavailable userInfo:nil] : why);
  }));
}

// The values stay in the app's own data.
static void KeepKeyValues(void) {
  Class store = NSUbiquitousKeyValueStore.class;
  NSString *name = @"com.tabonx.skyroom.icloud";
  NSUserDefaults *values = [[NSUserDefaults alloc] initWithSuiteName:name];
  method_setImplementation(class_getInstanceMethod(store, @selector(objectForKey:)), imp_implementationWithBlock(^id(id cloud, NSString *key) {
    return [values persistentDomainForName:name][key];
  }));
  method_setImplementation(class_getInstanceMethod(store, @selector(dictionaryRepresentation)), imp_implementationWithBlock(^NSDictionary *(id cloud) {
    return [values persistentDomainForName:name] ?: @{};
  }));
  method_setImplementation(class_getInstanceMethod(store, @selector(setObject:forKey:)), imp_implementationWithBlock(^(id cloud, id value, NSString *key) {
    [values setObject:value forKey:key];
  }));
  method_setImplementation(class_getInstanceMethod(store, @selector(removeObjectForKey:)), imp_implementationWithBlock(^(id cloud, NSString *key) {
    [values removeObjectForKey:key];
  }));
  method_setImplementation(class_getInstanceMethod(store, @selector(synchronize)), imp_implementationWithBlock(^BOOL(id cloud) {
    return YES;
  }));
}

void SRMacSignOutOfICloud(void) {
  NSDictionary *entitlements = SRMacEntitlements();
  if (entitlements[@"com.apple.developer.icloud-services"]) {
    SignOutOfCloudKit();
  }
  if (entitlements[@"com.apple.developer.ubiquity-kvstore-identifier"]) {
    KeepKeyValues();
  }
}
