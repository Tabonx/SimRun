// maccopy.m — see maccopy.h.
#import "maccopy.h"
#import "appcopy.h"
#import "device/environment.h"
#include <Security/Security.h>
#include <sys/file.h>
#include <sys/stat.h>

static NSString *Runs(void) {
  char temporary[PATH_MAX], real[PATH_MAX];
  confstr(_CS_DARWIN_USER_TEMP_DIR, temporary, sizeof temporary);
  return [@(realpath(temporary, real) ?: temporary) stringByAppendingPathComponent:[SRAppID() stringByAppendingString:@".mac"]];
}

// What the app has in its signature and the copy signed here can't: macOS would kill it at its start for an entitlement that takes a
// provisioning profile. src/mac/entitlements.m answers with it. Returns the entitlements for a service that the app doesn't get.
static NSArray<NSString *> *KeepSignature(NSString *app, NSString *file) {
  extern const CFStringRef kSecCodeInfoEntitlementsDER;
  SecStaticCodeRef code = NULL;
  CFDictionaryRef info = NULL;
  if (SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:app], kSecCSDefaultFlags, &code) == errSecSuccess) {
    SecCodeCopySigningInformation(code, kSecCSSigningInformation | kSecCSInternalInformation, &info);
    CFRelease(code);
  }
  NSDictionary *signature = CFBridgingRelease(info);
  NSArray *kept = @[ (__bridge id)kSecCodeInfoTeamIdentifier, (__bridge id)kSecCodeInfoEntitlements, (__bridge id)kSecCodeInfoEntitlementsDict, (__bridge id)kSecCodeInfoEntitlementsDER ];
  NSMutableDictionary *found = [NSMutableDictionary dictionary];
  for (NSString *key in kept) {
    found[key] = signature[key];
  }
  [found writeToFile:file atomically:NO];
  NSPredicate *restricted = [NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'com.apple.developer.' OR SELF BEGINSWITH 'com.apple.private.'"];
  NSPredicate *answered = [NSPredicate predicateWithFormat:@"SELF MATCHES 'com.apple.developer.(icloud|ubiquity|aps|team)-.*'"];
  NSPredicate *missing = [NSCompoundPredicate andPredicateWithSubpredicates:@[ restricted, [NSCompoundPredicate notPredicateWithSubpredicate:answered] ]];
  NSDictionary *entitlements = signature[(__bridge id)kSecCodeInfoEntitlementsDict];
  return [[entitlements.allKeys filteredArrayUsingPredicate:missing] sortedArrayUsingSelector:@selector(compare:)];
}

@implementation SRMacRun
// <temporary folder>/<SkyRoom>.mac/run-<number>, or nil and errno: EWOULDBLOCK if it is taken, EEXIST if what is there can't be deleted
+ (SRMacRun *)runNumber:(int)number {
  NSString *folder = [Runs() stringByAppendingFormat:@"/run-%d", number];
  int lock = open([folder stringByAppendingPathExtension:@"lock"].fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
  if (lock < 0) {
    return nil;
  }
  BOOL taken = !flock(lock, LOCK_EX | LOCK_NB);
  if (taken) {
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
  }
  if (!taken || mkdir(folder.fileSystemRepresentation, 0700)) {
    int error = errno;
    close(lock);
    errno = error;
    return nil;
  }
  SRMacRun *run = [SRMacRun new];
  run->_folder = folder;
  run->_lock = lock;
  return run;
}

+ (SRMacRun *)firstFree {
  SRMacRun *run = nil;
  for (int number = 1; !(run = [self runNumber:number]) && (errno == EWOULDBLOCK || errno == EEXIST); number++) {
  }
  return run;
}

- (void)end {
  if (_folder) {
    [NSFileManager.defaultManager removeItemAtPath:_folder error:nil];
    close(_lock);
  }
  _folder = nil;
}

- (void)dealloc {
  [self end];
}

+ (void)endThoseLeftBehind {
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:Runs() error:nil]) {
    if ([name hasPrefix:@"run-"] && [name.pathExtension isEqual:@"lock"]) {
      [[self runNumber:[name substringFromIndex:4].intValue] end];
    }
  }
}
@end

SRMacRun *SRMacCopy(NSString *app, NSArray<NSString *> **lacks, NSString **error) {
  mkdir(Runs().fileSystemRepresentation, 0700);
  SRMacRun *run = SRMacRun.firstFree;
  NSString *folder = run.folder;
  if (!run) {
    *error = [NSString stringWithFormat:@"Couldn't make a folder for a copy of this app in %@: %s", Runs(), strerror(errno)];
    return nil;
  }
  NSMutableArray<NSString *> *left = [NSMutableArray array];
  NSString *problem = SRCopyApp(app, [folder stringByAppendingPathComponent:app.lastPathComponent], ^BOOL(NSString *inside) {
    BOOL runsOutside = [@[ @"xpc", @"appex", @"systemextension" ] containsObject:inside.pathExtension];
    if (runsOutside) {
      [left addObject:inside.lastPathComponent];
    }
    return runsOutside;
  }, ^NSString *(NSString *path, BOOL machO) {
    return nil;
  });
  if (problem) {
    *error = [NSString stringWithFormat:@"Couldn't make a copy of this app that runs here: %@", problem];
    return nil;
  }
  NSArray<NSString *> *entitlements = KeepSignature(app, [folder stringByAppendingPathComponent:@"signature"]);
  NSMutableArray *all = [NSMutableArray array];
  if (left.count) {
    [all addObject:[@"extensions and XPC services, which macOS would run outside SkyRoom: " stringByAppendingString:[left componentsJoinedByString:@", "]]];
  }
  if (entitlements.count) {
    [all addObject:[@"entitlements that need Apple's signature: " stringByAppendingString:[entitlements componentsJoinedByString:@", "]]];
  }
  *lacks = all;
  return run;
}
