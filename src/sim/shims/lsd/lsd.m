// lsd.dylib — loaded into lsd, the LaunchServices daemon beside an app's SpringBoard (simns inserts it: SIMNS_DAEMON_INSERT).
//
// In a new data directory lsd registers the 700 apps and extensions of the runtime, which takes 10 s of processor time. It
// then saves what doesn't depend on the directory, SystemDataOnly-<database>, and goes on with the database itself. The first
// of those is kept for every SimRun on the Mac, and lsd finds it as its database in a new data directory (docs/springboard.md).
#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <copyfile.h>
#import <objc/runtime.h>

static NSString *const kSystem = @"SystemDataOnly-";

static NSString *Build(void) {
  return @(getenv("SIMULATOR_RUNTIME_BUILD_VERSION") ?: "");
}
// The database is full of the runtime's path, so it is good for this build at this path.
static NSString *Kept(void) {
  const char *folder = getenv("SIMRUN_LAUNCH_SERVICES"), *root = getenv("SIMULATOR_ROOT");
  if (!folder || !root || !Build().length) {
    return nil;
  }
  unsigned char hash[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(root, (CC_LONG)strlen(root), hash);
  return [@(folder) stringByAppendingFormat:@"/%@-%02x%02x%02x%02x", Build(), hash[0], hash[1], hash[2], hash[3]];
}
static NSString *SystemDatabase(NSString *folder) {
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL]) {
    if ([name hasPrefix:kSystem] && [name.pathExtension isEqualToString:@"csstore"]) {
      return name;
    }
  }
  return nil;
}
static BOOL Copy(NSString *from, NSString *to) {
  return copyfile(from.fileSystemRepresentation, to.fileSystemRepresentation, NULL, COPYFILE_DATA | COPYFILE_CLONE) == 0;
}
// Makes `folder` with what `fill` puts in it, all of it or nothing: other processes read it and make it too.
static BOOL Make(NSString *folder, BOOL (^fill)(NSString *partial)) {
  NSFileManager *files = NSFileManager.defaultManager;
  NSString *partial = [folder stringByAppendingFormat:@".%d", getpid()];
  [files removeItemAtPath:partial error:NULL];
  BOOL made = [files createDirectoryAtPath:partial withIntermediateDirectories:YES attributes:nil error:NULL] && fill(partial) &&
              rename(partial.fileSystemRepresentation, folder.fileSystemRepresentation) == 0;
  if (!made) {
    [files removeItemAtPath:partial error:NULL];
  }
  return made;
}

static void Keep(NSString *database, NSString *kept) {
  NSString *name = SystemDatabase(database);
  BOOL made = name && Make(kept, ^(NSString *partial) {
    return Copy([database stringByAppendingPathComponent:name], [partial stringByAppendingPathComponent:name]);
  });
  if (!made) {
    return;
  }
  NSString *folder = kept.stringByDeletingLastPathComponent;   // where the runtime was before
  for (NSString *other in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL]) {
    if ([other hasPrefix:[Build() stringByAppendingString:@"-"]] && !other.pathExtension.length && ![other isEqualToString:kept.lastPathComponent]) {
      [NSFileManager.defaultManager removeItemAtPath:[folder stringByAppendingPathComponent:other] error:NULL];
    }
  }
}

__attribute__((constructor)) static void Init(void) {
  NSString *database = [NSHomeDirectory() stringByAppendingPathComponent:@"var/db/lsd"], *kept = Kept(), *name = SystemDatabase(kept);
  if (!kept) {
    return;
  }
  if (name) {   // rename() replaces no folder that has something in it
    Make(database, ^BOOL(NSString *partial) {
      NSString *from = [kept stringByAppendingPathComponent:name];
      return Copy(from, [partial stringByAppendingPathComponent:name]) &&
             Copy(from, [partial stringByAppendingPathComponent:[name substringFromIndex:kSystem.length]]);
    });
    return;
  }
  SEL replace = @selector(replaceItemAtURL:withItemAtURL:backupItemName:options:resultingItemURL:error:);   // how lsd saves it
  Method m = class_getInstanceMethod(NSFileManager.class, replace);
  BOOL (*original)(id, SEL, NSURL *, NSURL *, NSString *, NSFileManagerItemReplacementOptions, NSURL **, NSError **) = (void *)method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(
    ^BOOL(id files, NSURL *item, NSURL *new, NSString *backup, NSFileManagerItemReplacementOptions options, NSURL **result, NSError **error) {
      BOOL replaced = original(files, replace, item, new, backup, options, result, error);
      if (replaced && [item.lastPathComponent hasPrefix:kSystem]) {
        Keep(database, kept);
      }
      return replaced;
    }));
}
