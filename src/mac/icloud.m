#import "mac.h"
#include <dlfcn.h>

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
  Class container = NSClassFromString(@"CKContainerImplementation"), connection = NSClassFromString(@"CKXPCConnection"), operation = NSClassFromString(@"CKOperation");
  SEL account = sel_registerName("accountInfoWithCompletionHandler:"), failed = sel_registerName("_handleRemoteProxyFailureWithError:");
  SEL connect = sel_registerName("getContainerScopedDaemonProxyCreatorForContainerSetupInfo:exportedProxy:synchronous:completionHandler:");
  void (*original)(id, SEL, NSError *) = (void *)SRMacMethod(operation, failed);
  if (!SRMethod(builder, @selector(build), "@@:") || !SRMethod(container, account, "v@:@") || !SRMethod(connection, connect, "v@:@@B@") || !SRMethod(operation, failed, "v@:@") ||
      !SRMethod(object_getClass(error), @selector(errorForAccountStatus:), "@@:q")) {
    fprintf(stderr, "skyroom: CloudKit of this version of macOS isn't known, so the app hears that iCloud is unavailable, not that nobody is signed in\n");
    return;
  }
  SRReplace(container, account, ^(id own, void (^done)(id info, NSError *error)) {
    id info = [builder new];
    [info setAccountStatus:kNoAccount];
    info = [info build];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      done(info, nil);
    });
  });
  SRReplace(connection, connect, ^(id own, id setup, id proxy, BOOL waits, void (^done)(id daemon, NSError *error)) {
    done(nil, [error errorForAccountStatus:kNoAccount]);
  });
  // the public database needs no account, only cloudd
  SRReplace(operation, failed, ^(NSObject *own, NSError *why) {
    BOOL public = [own respondsToSelector:@selector(database)] && [[own database] databaseScope] == kPublicDatabase;
    original(own, failed, public ? [NSError errorWithDomain:@"CKErrorDomain" code:kServiceUnavailable userInfo:nil] : why);
  });
}

// The values stay in the app's own data.
static void KeepKeyValues(void) {
  Class store = NSUbiquitousKeyValueStore.class;
  NSString *name = @"com.tabonx.skyroom.icloud";
  NSUserDefaults *values = [[NSUserDefaults alloc] initWithSuiteName:name];
  SRReplace(store, @selector(objectForKey:), ^id(id cloud, NSString *key) {
    return [values persistentDomainForName:name][key];
  });
  SRReplace(store, @selector(dictionaryRepresentation), ^NSDictionary *(id cloud) {
    return [values persistentDomainForName:name] ?: @{};
  });
  SRReplace(store, @selector(setObject:forKey:), ^(id cloud, id value, NSString *key) {
    [values setObject:value forKey:key];
  });
  SRReplace(store, @selector(removeObjectForKey:), ^(id cloud, NSString *key) {
    [values removeObjectForKey:key];
  });
  SRReplace(store, @selector(synchronize), ^BOOL(id cloud) {
    return YES;
  });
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
