// icloud — NSUbiquitousKeyValueStore without iCloud (docs/system.md): syncdefaultsd's part. A profile signed out has its
// values in its container. One signed in reads and writes those of the account, which is but a name, in a directory that
// all profiles have, and hears of the others' changes by watching it.
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <sys/stat.h>
#import "app.h"
#import "system/system.h"

@interface NSObject (SRSyncedDefaults)
+ (NSXPCInterface *)daemonProtocolInterface;
+ (NSXPCInterface *)clientProtocolInterface;
- (id)storeID;
- (NSString *)identifier;
- (void)storeDidChangeWithStoreID:(id)store changeDictionary:(NSDictionary *)changes;
@end

enum { kServerChange = 0, kAccountChange = 3, kMaximumKeys = 1024, kMaximumSize = 1 << 20 };
static NSString *const kChange = @"NSUbiquitousKeyValueStoreDidChangeExternallyNotificationUserInfo", *const kToken = @"ChangeToken";

static dispatch_queue_t gQueue;
static NSString *gAccount;   // nil: signed out
static NSHashTable *gServices;
static dispatch_source_t gWatch;

// ---------------------------------------------------------------- the values
static NSString *SROwnDirectory(void) {
  return SRStateFile(@"iCloud");
}
static NSString *SRStores(NSString *account) {
  if (!account) {
    return [SROwnDirectory() stringByAppendingPathComponent:@"Stores"];
  }
  NSString *shared = NSProcessInfo.processInfo.environment[@"SIMULATOR_SHARED_RESOURCES_DIRECTORY"];
  NSString *name = [[account stringByReplacingOccurrencesOfString:@"/" withString:@":"] stringByAppendingString:@".account"];
  return [NSString pathWithComponents:@[ shared, @"Library/SimRun/iCloud", name ]];
}
static NSString *SRDevice(void) {   // of whom a change is
  struct stat st = {0};
  stat(NSHomeDirectory().fileSystemRepresentation, &st);
  return [NSString stringWithFormat:@"%llu", st.st_ino];
}

// Opens a store, { count: of its changes, keys: { key: { value, date, count: when it changed, by } } }. A key without a value
// was removed. `edit` says whether it changed it.
static NSMutableDictionary *SROpenStore(NSString *account, NSString *identifier, BOOL (^edit)(NSMutableDictionary *store)) {
  NSString *directory = SRStores(account), *name = [identifier stringByReplacingOccurrencesOfString:@"/" withString:@":"];
  [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
  NSString *file = [directory stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"plist"]];
  int lock = open([directory stringByAppendingPathComponent:@".lock"].fileSystemRepresentation, O_CREAT | O_RDWR | O_EXLOCK | O_CLOEXEC, 0644);
  NSData *data = [NSData dataWithContentsOfFile:file];
  NSMutableDictionary *store = data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainers format:NULL error:NULL] : nil;
  store = store ?: [@{ @"count": @0, @"keys": [NSMutableDictionary dictionary] } mutableCopy];
  if (edit && edit(store)) {
    [[NSPropertyListSerialization dataWithPropertyList:store format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL] writeToFile:file atomically:YES];
  }
  close(lock);
  return store;
}
static void SRPut(NSMutableDictionary *store, NSString *key, id value, NSDate *date) {
  store[@"count"] = @([store[@"count"] integerValue] + 1);
  NSMutableDictionary *entry = [@{ @"date": date, @"count": store[@"count"], @"by": SRDevice() } mutableCopy];
  entry[@"value"] = value;
  store[@"keys"][key] = entry;
}
static NSDictionary *SRValues(NSDictionary *store) {
  NSMutableDictionary *values = [NSMutableDictionary dictionary];
  [store[@"keys"] enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *entry, BOOL *stop) {
    values[key] = entry[@"value"];
  }];
  return values;
}
static BOOL SRFits(NSDictionary *values) {
  NSUInteger size = 0;
  for (id value in values.allValues) {
    size += [NSPropertyListSerialization dataWithPropertyList:value format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL].length;
  }
  return values.count <= kMaximumKeys && size <= kMaximumSize;
}

// ---------------------------------------------------------------- changes of others
// A client's token says how many changes of which account it has heard of.
static NSData *SRToken(NSDictionary *store) {
  return [NSPropertyListSerialization dataWithPropertyList:@[ store[@"count"], gAccount ?: @"" ] format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
}
static NSInteger SRHeard(NSData *token) {
  NSArray *t = token ? [NSPropertyListSerialization propertyListWithData:token options:0 format:NULL error:NULL] : nil;
  return [t.lastObject isEqual:gAccount ?: @""] ? [t[0] integerValue] : 0;
}
static NSDictionary *SRChangesSince(NSData *token, NSDictionary *store) {
  NSMutableArray *keys = [NSMutableArray array];
  [store[@"keys"] enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *entry, BOOL *stop) {
    if ([entry[@"count"] integerValue] > SRHeard(token) && ![entry[@"by"] isEqual:SRDevice()]) {
      [keys addObject:key];
    }
  }];
  NSMutableDictionary *changes = [@{ kToken: SRToken(store) } mutableCopy];
  if (keys.count) {
    changes[kChange] = @{ NSUbiquitousKeyValueStoreChangeReasonKey: @(kServerChange), NSUbiquitousKeyValueStoreChangedKeysKey: keys };
  }
  return changes;
}
static NSString *SRTokens(void) {
  return [SROwnDirectory() stringByAppendingPathComponent:@"tokens.plist"];
}

// ---------------------------------------------------------------- SYDDaemonProtocol, but for what Settings asks
@interface SRKeyValueService : NSObject
@property (weak) NSXPCConnection *connection;
@property NSMutableDictionary<NSString *, NSData *> *heard;   // the registered stores
@property NSMutableDictionary<NSString *, id> *storeIDs;
@end
@implementation SRKeyValueService
- (void)tellChanges {
  for (NSString *identifier in self.storeIDs) {
    NSDictionary *changes = SRChangesSince(self.heard[identifier], SROpenStore(gAccount, identifier, nil));
    self.heard[identifier] = changes[kToken];
    if (changes[kChange]) {
      [self.connection.remoteObjectProxy storeDidChangeWithStoreID:self.storeIDs[identifier] changeDictionary:changes];
    }
  }
}
- (void)tellAccount {
  for (NSString *identifier in self.storeIDs) {
    [self.connection.remoteObjectProxy storeDidChangeWithStoreID:self.storeIDs[identifier]
                                                changeDictionary:@{ kChange: @{ NSUbiquitousKeyValueStoreChangeReasonKey: @(kAccountChange) } }];
  }
}
- (void)registerForChangeNotificationsForStoreWithConfiguration:(id)c reply:(void (^)(NSError *))reply {
  dispatch_async(gQueue, ^{
    NSString *identifier = [[c storeID] identifier];
    self.storeIDs[identifier] = [c storeID];
    self.heard[identifier] = [NSDictionary dictionaryWithContentsOfFile:SRTokens()][identifier];
    reply(nil);
  });
}
- (void)objectForKey:(NSString *)key inStoreWithConfiguration:(id)c reply:(void (^)(id, NSError *))reply {
  dispatch_async(gQueue, ^{
    reply(SROpenStore(gAccount, [[c storeID] identifier], nil)[@"keys"][key][@"value"], nil);
  });
}
- (void)dictionaryRepresentationForStoreWithConfiguration:(id)c reply:(void (^)(NSDictionary *, NSError *))reply {
  dispatch_async(gQueue, ^{
    reply(SRValues(SROpenStore(gAccount, [[c storeID] identifier], nil)), nil);
  });
}
- (void)setObject:(id)value forKey:(NSString *)key inStoreWithConfiguration:(id)c reply:(void (^)(NSError *))reply {
  dispatch_async(gQueue, ^{
    __block BOOL fits = YES;
    SROpenStore(gAccount, [[c storeID] identifier], ^BOOL(NSMutableDictionary *store) {
      NSMutableDictionary *values = [SRValues(store) mutableCopy];
      if ([values[key] isEqual:value]) {
        return NO;
      }
      values[key] = value;
      fits = SRFits(values);
      if (fits) {
        SRPut(store, key, value, NSDate.date);
      }
      return fits;
    });
    reply(fits ? nil : [NSError errorWithDomain:@"SyncedDefaults" code:6666 userInfo:@{ NSLocalizedDescriptionKey: @"The store is full" }]);
  });
}
- (void)removeObjectForKey:(NSString *)key inStoreWithConfiguration:(id)c reply:(void (^)(NSError *))reply {
  dispatch_async(gQueue, ^{
    SROpenStore(gAccount, [[c storeID] identifier], ^BOOL(NSMutableDictionary *store) {
      BOOL there = store[@"keys"][key][@"value"] != nil;
      if (there) {
        SRPut(store, key, nil, NSDate.date);
      }
      return there;
    });
    reply(nil);
  });
}
- (void)synchronizeStoreWithConfiguration:(id)c completionHandler:(void (^)(NSError *))reply {
  reply(nil);
}
- (void)changeTokenForStoreWithConfiguration:(id)c reply:(void (^)(NSData *, NSError *))reply {
  dispatch_async(gQueue, ^{
    reply([NSDictionary dictionaryWithContentsOfFile:SRTokens()][[[c storeID] identifier]], nil);
  });
}
- (void)saveChangeToken:(NSData *)token forStoreWithConfiguration:(id)c reply:(void (^)(NSError *))reply {
  dispatch_async(gQueue, ^{
    NSMutableDictionary *tokens = [NSMutableDictionary dictionaryWithContentsOfFile:SRTokens()] ?: [NSMutableDictionary dictionary];
    tokens[[[c storeID] identifier]] = token;
    [NSFileManager.defaultManager createDirectoryAtPath:SROwnDirectory() withIntermediateDirectories:YES attributes:nil error:NULL];
    [tokens writeToFile:SRTokens() atomically:YES];
    reply(nil);
  });
}
- (void)changeDictionarySinceChangeToken:(NSData *)token inStoreWithConfiguration:(id)c reply:(void (^)(NSDictionary *, NSError *))reply {
  dispatch_async(gQueue, ^{
    NSString *identifier = [[c storeID] identifier];
    NSDictionary *changes = SRChangesSince(token, SROpenStore(gAccount, identifier, nil));
    self.heard[identifier] = changes[kToken];
    reply(changes, nil);
  });
}
@end

// ---------------------------------------------------------------- the account
static NSString *SRAccountFile(void) {   // SimRun writes it while the app doesn't run (server/system.m)
  return [SROwnDirectory() stringByAppendingPathComponent:@"account"];
}

// The values of a profile that signs in go to the account, but for those the account has newer ones of.
static void SREnterAccount(void) {
  gAccount = [NSString stringWithContentsOfFile:SRAccountFile() encoding:NSUTF8StringEncoding error:NULL];
  if (gWatch) {
    dispatch_source_cancel(gWatch);
    gWatch = nil;
  }
  if (!gAccount) {
    return;
  }
  NSFileManager *fm = NSFileManager.defaultManager;
  for (NSString *file in [fm contentsOfDirectoryAtPath:SRStores(nil) error:NULL]) {
    if (![file.pathExtension isEqual:@"plist"]) {
      continue;
    }
    NSDictionary *own = SROpenStore(nil, file.stringByDeletingPathExtension, nil)[@"keys"];
    SROpenStore(gAccount, file.stringByDeletingPathExtension, ^BOOL(NSMutableDictionary *store) {
      for (NSString *key in own) {
        NSDate *theirs = store[@"keys"][key][@"date"];
        if (own[key][@"value"] && (!theirs || [theirs compare:own[key][@"date"]] == NSOrderedAscending)) {
          SRPut(store, key, own[key][@"value"], own[key][@"date"]);
        }
      }
      return YES;
    });
  }
  [fm removeItemAtPath:SRStores(nil) error:NULL];
  [fm createDirectoryAtPath:SRStores(gAccount) withIntermediateDirectories:YES attributes:nil error:NULL];
  int directory = open(SRStores(gAccount).fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
  if (directory < 0) {
    return;
  }
  gWatch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, directory, DISPATCH_VNODE_WRITE, gQueue);
  dispatch_source_set_event_handler(gWatch, ^{
    [gServices.allObjects makeObjectsPerformSelector:@selector(tellChanges)];
  });
  dispatch_source_set_cancel_handler(gWatch, ^{
    close(directory);
  });
  dispatch_resume(gWatch);
}

static void SRSignIn(NSString *account) {   // nil: out
  if (account == gAccount || [account isEqual:gAccount]) {
    return;
  }
  [NSFileManager.defaultManager createDirectoryAtPath:SROwnDirectory() withIntermediateDirectories:YES attributes:nil error:NULL];
  if (account) {
    [account writeToFile:SRAccountFile() atomically:YES encoding:NSUTF8StringEncoding error:NULL];
  } else {
    unlink(SRAccountFile().fileSystemRepresentation);
  }
  SREnterAccount();
  [gServices.allObjects makeObjectsPerformSelector:@selector(tellAccount)];
  [gServices.allObjects makeObjectsPerformSelector:@selector(tellChanges)];
}

void SRiCloudStart(void) {
  gQueue = dispatch_queue_create("dev.simrun.icloud", DISPATCH_QUEUE_SERIAL);
  gServices = [NSHashTable weakObjectsHashTable];
  dispatch_async(gQueue, ^{
    SREnterAccount();
  });
  SRStandInFor(@"com.apple.kvsd", ^(NSXPCConnection *connection) {
    SRKeyValueService *service = [SRKeyValueService new];
    service.connection = connection;
    service.heard = [NSMutableDictionary dictionary];
    service.storeIDs = [NSMutableDictionary dictionary];
    dispatch_sync(gQueue, ^{
      [gServices addObject:service];
    });
    Class client = NSClassFromString(@"SYDClientToDaemonConnection");
    connection.exportedInterface = [client daemonProtocolInterface];
    connection.remoteObjectInterface = [client clientProtocolInterface];
    connection.exportedObject = service;
  });
  SRSystemOn(@"icloud", ^(NSDictionary *args, SRSystemReply reply) {
    id action = args[@"action"], account = [action isEqual:@"sign-in"] ? args[@"value"] : nil;
    if (action && !([action isEqual:@"sign-out"] || ([account isKindOfClass:NSString.class] && [account length]))) {
      reply(nil, @"icloud takes sign-in and the name of an account, or sign-out");
      return;
    }
    dispatch_async(gQueue, ^{
      if (action) {
        SRSignIn(account);
      }
      NSString *now = gAccount;
      dispatch_async(dispatch_get_main_queue(), ^{
        reply(now ? @{ @"account": now } : @{}, nil);
      });
    });
  });
}
