// maccopy.m — see maccopy.h.
#import "maccopy.h"
#import "appcopy.h"
#import "device/environment.h"
#include <Security/Security.h>
#include <fts.h>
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

// Each file at `path` and when it last changed, which no program can set.
static NSString *Stamp(NSString *path) {
  NSMutableString *stamp = [NSMutableString string];
  FTS *tree = fts_open((char *[]){ (char *)path.fileSystemRepresentation, NULL }, FTS_PHYSICAL | FTS_COMFOLLOW | FTS_NOCHDIR, NULL);
  for (FTSENT *e; tree && (e = fts_read(tree));) {
    if (e->fts_info != FTS_DP) {
      struct stat *s = e->fts_statp;
      [stamp appendFormat:@"%s %llu %ld.%09ld\n", e->fts_path, s->st_ino, s->st_ctimespec.tv_sec, s->st_ctimespec.tv_nsec];
    }
  }
  if (tree) {
    fts_close(tree);
  }
  return stamp;
}

@interface SRMacRun ()
@property NSString *app, *original, *stamp;   // the copy, and what it and the app were when it was made
@property NSArray<NSString *> *left;          // what the copy lacks
@end

@implementation SRMacRun
static NSMutableArray<SRMacRun *> *gEnded;   // their copies are still there

+ (void)initialize {
  gEnded = [NSMutableArray array];
}

static int Lock(NSString *folder) {   // or -1 and errno: EWOULDBLOCK if anybody has it
  int lock = open([folder stringByAppendingPathExtension:@"lock"].fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
  if (lock >= 0 && flock(lock, LOCK_EX | LOCK_NB)) {
    int error = errno;
    close(lock);
    errno = error;
    return -1;
  }
  return lock;
}

// <temporary folder>/<SkyRoom>.mac/run-<number>, or nil and errno: EWOULDBLOCK if it is taken, EEXIST if what is there can't be deleted
+ (SRMacRun *)runNumber:(int)number {
  NSString *folder = [Runs() stringByAppendingFormat:@"/run-%d", number];
  int lock = Lock(folder);
  if (lock < 0) {
    return nil;
  }
  [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
  if (mkdir(folder.fileSystemRepresentation, 0700)) {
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

// One that has ended with a copy of what is `original` now. If there is none, the oldest makes room for another copy.
+ (SRMacRun *)endedWith:(NSString *)original {
  SRMacRun *run = nil;
  @synchronized(gEnded) {
    for (SRMacRun *ended in gEnded) {
      run = [ended.original isEqual:original] ? ended : run;
    }
    run = run ?: gEnded.firstObject;
    if (run) {
      [gEnded removeObject:run];
    }
  }
  if ([run.original isEqual:original] && run.hasOnlyItsCopy) {
    return run;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    [run delete];
  });
  return nil;
}

- (BOOL)hasOnlyItsCopy {
  NSFileManager *files = NSFileManager.defaultManager;
  NSString *name = self.app.lastPathComponent;
  for (NSString *other in [files contentsOfDirectoryAtPath:_folder error:nil]) {
    if ([other compare:name] != NSOrderedSame && ![files removeItemAtPath:[_folder stringByAppendingPathComponent:other] error:nil]) {
      return NO;
    }
  }
  return [Stamp(self.app) isEqual:self.stamp];
}

// The app's process had the lock too, and so has a program it has left running with its open files. Such a one keeps the folder.
- (void)end {
  close(_lock);
  _lock = Lock(_folder);
  if (_lock < 0) {
    _folder = nil;
    return;
  }
  @synchronized(gEnded) {
    [gEnded addObject:self];
  }
}

- (void)delete {
  if (_folder) {
    [NSFileManager.defaultManager removeItemAtPath:_folder error:nil];
    close(_lock);
  }
  _folder = nil;
}

- (void)dealloc {
  [self delete];
}

+ (void)deleteEnded {
  @synchronized(gEnded) {
    [gEnded makeObjectsPerformSelector:@selector(delete)];
  }
}

+ (void)deleteThoseLeftBehind {
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:Runs() error:nil]) {
    if ([name hasPrefix:@"run-"] && !name.pathExtension.length) {
      [[self runNumber:[name substringFromIndex:4].intValue] delete];
    }
  }
}
@end

SRMacRun *SRMacCopy(NSString *app, NSArray<NSString *> **lacks, NSString **error) {
  mkdir(Runs().fileSystemRepresentation, 0700);
  NSString *original = Stamp(app);
  SRMacRun *run = [SRMacRun endedWith:original] ?: SRMacRun.firstFree;
  NSString *folder = run.folder;
  if (!run) {
    *error = [NSString stringWithFormat:@"Couldn't make a folder for a copy of this app in %@: %s", Runs(), strerror(errno)];
    return nil;
  }
  if (!run.stamp) {
    NSMutableArray<NSString *> *left = [NSMutableArray array];
    run.app = [folder stringByAppendingPathComponent:app.lastPathComponent];
    NSString *problem = SRCopyApp(app, run.app, ^BOOL(NSString *inside) {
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
    run.left = left;
    run.original = original;
    run.stamp = Stamp(run.app);
  }
  NSArray<NSString *> *entitlements = KeepSignature(app, [folder stringByAppendingPathComponent:@"signature"]);
  NSMutableArray *all = [NSMutableArray array];
  if (run.left.count) {
    [all addObject:[@"extensions and XPC services, which macOS would run outside SkyRoom: " stringByAppendingString:[run.left componentsJoinedByString:@", "]]];
  }
  if (entitlements.count) {
    [all addObject:[@"entitlements that need Apple's signature: " stringByAppendingString:[entitlements componentsJoinedByString:@", "]]];
  }
  *lacks = all;
  return run;
}
