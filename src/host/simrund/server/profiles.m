// profiles.m — apps' data containers (server.h): deleting them, and those that agents' headless runs leave behind.
#import "server.h"
#include <fnmatch.h>
#include <sys/clonefile.h>
#include <sys/xattr.h>

// On a profile's container that only headless runs have used, so nobody misses it: it may go once it is unused.
static const char kDisposable[] = "dev.simrun.disposable";

BOOL SRIsDisposable(NSString *container) {
  return getxattr(container.fileSystemRepresentation, kDisposable, NULL, 0, 0, 0) >= 0;
}
void SRSetDisposable(NSString *container, BOOL disposable) {
  if (disposable) {
    setxattr(container.fileSystemRepresentation, kDisposable, "", 0, 0, 0);
  } else {
    removexattr(container.fileSystemRepresentation, kDisposable, 0);
  }
}

static NSString *Trash(void) {
  return [[SREnvironment dataDirectory] stringByAppendingPathComponent:@"States/.trash"];
}
void SRDiscard(NSString *path) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *trash = [Trash() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  [fm createDirectoryAtPath:Trash() withIntermediateDirectories:YES attributes:nil error:nil];
  if (rename(path.fileSystemRepresentation, trash.fileSystemRepresentation) == 0) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      [fm removeItemAtPath:trash error:nil];
    });
  }
}

@implementation SRServer (Profiles)

static NSString *ContainerOf(SRRequest *r) {
  return [SREnvironment containerPathForIdentifier:[SREnvironment containerIdentifierForExecutable:r.argv.firstObject] profile:r.profile];
}

- (void)willUseContainerOf:(SRRequest *)r {
  NSString *container = ContainerOf(r);
  if ([_discarded containsObject:container]) {
    [self stopSimDaemonsNamed:@"cfprefsd"];
    [_discarded removeAllObjects];
  }
  if (r.profile && r.headless && access(container.fileSystemRepresentation, F_OK)) {
    [NSFileManager.defaultManager createDirectoryAtPath:container withIntermediateDirectories:YES attributes:nil error:nil];
    SRSetDisposable(container, YES);
  } else if (!r.headless) {
    SRSetDisposable(container, NO);
  }
  [self didUseContainerOf:r];
}
- (void)didUseContainerOf:(SRRequest *)r {
  utimes(ContainerOf(r).fileSystemRepresentation, NULL);
}

// The cfprefsd that all apps share keeps the preferences of a container by its path, also of one that is gone, and would
// give them to a new one there: willUseContainerOf: stops it then, not now, as few names are used again.
- (void)deleteContainerOf:(NSString *)ident profile:(NSString *)profile {
  NSString *container = [SREnvironment containerPathForIdentifier:ident profile:profile];
  _discarded = _discarded ?: [NSMutableSet set];
  [_discarded addObject:container];
  SRDiscard(container);
  if (profile) {
    rmdir(container.stringByDeletingLastPathComponent.fileSystemRepresentation);   // fails while there are others
  } else {
    // cfprefsd copies a domain missing from a container from the shared Preferences (where every app's preferences
    // lived before apps had containers); don't let a stale copy come back
    [NSFileManager.defaultManager removeItemAtPath:[[SREnvironment dataDirectory] stringByAppendingFormat:@"/Library/Preferences/%@.plist", ident] error:nil];
  }
  LOG(@"deleted the data of %@ in profile %@", ident, profile ?: @"default");
}

// New profiles with the data of another, for `simrun capture -p`.
- (NSDictionary *)copyProfile:(NSString *)profile of:(NSString *)ident to:(NSArray<NSString *> *)names {
  NSString *from = [SREnvironment containerPathForIdentifier:ident profile:[SREnvironment normalizedProfile:profile]];
  if (access(from.fileSystemRepresentation, F_OK)) {
    return SRError(@"failed", @"%@ has no profile \"%@\"", ident, profile);
  }
  [self stopSimDaemonsNamed:@"cfprefsd"];   // it writes what it holds
  for (NSString *name in names) {
    NSString *to = [SREnvironment containerPathForIdentifier:ident profile:name];
    [NSFileManager.defaultManager createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (clonefile(from.fileSystemRepresentation, to.fileSystemRepresentation, CLONE_NOFOLLOW)) {
      return SRError(@"failed", @"Can't copy profile %@: %s", profile, strerror(errno));
    }
    SRSetDisposable(to, YES);
  }
  return @{ @"id": ident };
}

// `simrun profiles delete`: { deleted, running }, the latter being those it can't delete now.
- (NSDictionary *)changeProfilesRequest:(NSDictionary *)d {
  NSString *app = SRString(d, @"app"), *ident = [self identifierOf:app];
  if (!ident) {
    return SRError(@"no_such_app", @"No app \"%@\" has any data here: give its bundle ID (simrun profiles lists them), its .app or a running app", app);
  }
  if (d[@"copy"]) {
    return [self copyProfile:SRString(d, @"copy") of:ident to:d[@"to"]];
  }
  NSArray<NSString *> *all = [SREnvironment profilesForIdentifier:ident];
  NSMutableOrderedSet<NSString *> *chosen = [NSMutableOrderedSet orderedSet];
  for (NSString *pattern in d[@"delete"]) {
    NSUInteger before = chosen.count;
    for (NSString *profile in all) {
      BOOL named = [profile isEqualToString:pattern];
      if (named || (![profile isEqualToString:@"default"] && !fnmatch(pattern.UTF8String, profile.UTF8String, 0))) {
        [chosen addObject:profile];
      }
    }
    if (chosen.count == before) {
      return SRError(@"failed", @"%@ has no profile \"%@\". It has: %@", ident, pattern, all.count ? [all componentsJoinedByString:@", "] : @"none");
    }
  }
  NSMutableArray *deleted = [NSMutableArray array], *running = [NSMutableArray array];
  for (NSString *name in chosen) {
    NSString *profile = [SREnvironment normalizedProfile:name];
    if ([self launchesOf:ident profile:profile].count) {
      [running addObject:name];
    } else {
      [self deleteContainerOf:ident profile:profile];
      [deleted addObject:name];
    }
  }
  return @{ @"id": ident, @"deleted": deleted, @"running": running };
}

// Deletes the disposable profiles nobody has used for SIMRUN_PROFILE_IDLE seconds (default a week, 0 = never).
- (void)deleteUnusedProfiles {
  const char *e = getenv("SIMRUN_PROFILE_IDLE");
  double limit = e ? atof(e) : 7 * 24 * 3600;
  if (limit <= 0) {
    return;
  }
  void (^clean)(NSTimer *) = ^(NSTimer *t) {
    for (NSString *ident in [SREnvironment containerIdentifiers]) {
      for (NSString *name in [SREnvironment profilesForIdentifier:ident]) {
        NSString *profile = [SREnvironment normalizedProfile:name], *path = [SREnvironment containerPathForIdentifier:ident profile:profile];
        struct stat st;
        if (profile && SRIsDisposable(path) && !stat(path.fileSystemRepresentation, &st) && time(NULL) - st.st_mtime >= limit &&
            ![self launchesOf:ident profile:profile].count) {
          [self deleteContainerOf:ident profile:profile];
        }
      }
    }
  };
  NSString *left = Trash();   // what a SimRun that ended didn't get to
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:left error:nil]) {
      [NSFileManager.defaultManager removeItemAtPath:[left stringByAppendingPathComponent:name] error:nil];
    }
  });
  [NSTimer scheduledTimerWithTimeInterval:MIN(limit / 4, 10) repeats:NO block:clean];
  [NSTimer scheduledTimerWithTimeInterval:MIN(limit / 4, 3600) repeats:YES block:clean];
}
@end
