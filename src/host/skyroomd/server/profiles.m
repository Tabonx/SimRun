// profiles.m — apps' data containers (server.h): deleting them, and those that agents' headless runs leave behind.
#import "server.h"
#include <fnmatch.h>
#include <fts.h>

static NSString *Trash(void) {
  return [[SREnvironment dataDirectory] stringByAppendingPathComponent:@"States/.trash"];
}
// Also folders that AppKit has left read-only. Files keep their mode, as one may have another name outside.
static void Delete(NSString *path) {
  FTS *tree = fts_open((char *[]){ (char *)path.fileSystemRepresentation, NULL }, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, NULL);
  for (FTSENT *e; tree && (e = fts_read(tree));) {
    if (e->fts_info == FTS_D && (e->fts_statp->st_mode & S_IRWXU) != S_IRWXU) {
      lchmod(e->fts_path, S_IRWXU);
    }
  }
  if (tree) {
    fts_close(tree);
  }
  [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}
BOOL SRDiscard(NSString *path) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *trash = [Trash() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  [fm createDirectoryAtPath:Trash() withIntermediateDirectories:YES attributes:nil error:nil];
  if (rename(path.fileSystemRepresentation, trash.fileSystemRepresentation)) {
    int why = errno;
    BOOL gone = access(path.fileSystemRepresentation, F_OK) && errno == ENOENT;
    errno = why;
    return gone;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    Delete(trash);
  });
  return YES;
}

static BOOL Exchange(NSString *one, NSString *other) {
  const char *a = one.fileSystemRepresentation, *b = other.fileSystemRepresentation;
  return !renamex_np(a, b, RENAME_SWAP) || (errno == ENOENT && (!rename(a, b) || (errno == ENOENT && !rename(b, a))));
}
NSString *SRReplace(NSDictionary<NSString *, NSString *> *replacements, NSString *(^last)(void)) {
  NSMutableArray<NSString *> *done = [NSMutableArray array];
  NSString *problem = nil;
  for (NSString *path in replacements) {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (!Exchange(path, replacements[path])) {
      problem = [NSString stringWithFormat:@"Can't replace %@: %s", path, strerror(errno)];
      break;
    }
    [done addObject:path];
  }
  problem = problem ?: last ? last() : nil;
  for (NSString *path in problem ? done : @[]) {
    Exchange(path, replacements[path]);
  }
  return problem;
}

NSString *SRContainerOf(SRClaim *c) {
  return [SREnvironment containerPathForIdentifier:c.identifier profile:c.profile];
}

@implementation SRServer (Profiles)

- (void)willUseContainerOf:(SRRequest *)r {
  NSString *container = SRContainerOf(r);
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
  utimes(SRContainerOf(r).fileSystemRepresentation, NULL);
}

- (NSDictionary *)noProfile:(NSString *)name of:(NSString *)ident {
  NSArray<NSString *> *all = [SREnvironment profilesForIdentifier:ident];
  return SRError(@"failed", @"%@ has no profile \"%@\". It has: %@", ident, name, all.count ? [all componentsJoinedByString:@", "] : @"none");
}

// The cfprefsd that all apps share keeps the preferences of a container by its path, also of one that is gone, and would
// give them to a new one there: willUseContainerOf: stops it then, not now, as not every name is used again. macOS apps run without it.
- (NSString *)deleteContainerOf:(NSString *)ident profile:(NSString *)profile {
  NSString *container = [SREnvironment containerPathForIdentifier:ident profile:profile];
  if (!SRDiscard(container)) {
    NSString *problem = [NSString stringWithFormat:@"Can't delete the data of %@ in profile %@: %s", ident, profile ?: @"default", strerror(errno)];
    LOG(@"%@", problem);
    return problem;
  }
  [_copiedFor removeObjectForKey:container];
  if (![ident hasPrefix:SR_MAC_IDENTIFIER]) {
    _discarded = _discarded ?: [NSMutableSet set];
    [_discarded addObject:container];
  }
  if (profile) {
    rmdir(container.stringByDeletingLastPathComponent.fileSystemRepresentation);   // fails while there are others
  } else {
    // cfprefsd copies a domain missing from a container from the shared Preferences (where every app's preferences
    // lived before apps had containers); don't let a stale copy come back
    [NSFileManager.defaultManager removeItemAtPath:[[SREnvironment dataDirectory] stringByAppendingFormat:@"/Library/Preferences/%@.plist", ident] error:nil];
  }
  LOG(@"deleted the data of %@ in profile %@", ident, profile ?: @"default");
  return nil;
}

- (BOOL)captureNeeds:(NSString *)container except:(pid_t)owner {
  pid_t capture = _copiedFor[container].intValue;
  return capture && capture != owner && !kill(capture, 0);
}

- (void)profilesRequest:(NSDictionary *)d client:(SRClient *)client {
  if (d[@"delete"] || d[@"copy"]) {
    [client finish:[self changeProfilesRequest:d]];
    return;
  }
  NSArray *ids = [SREnvironment containerIdentifiers];
  if (SRString(d, @"app")) {
    NSDictionary *none = nil;
    NSString *ident = [self identifierOf:SRString(d, @"app") error:&none];
    if (!ident) {
      [client finish:none];
      return;
    }
    ids = @[ ident ];
  }
  NSMutableArray *apps = [NSMutableArray array];
  for (NSString *ident in ids) {
    NSArray<NSString *> *profiles = [SREnvironment profilesForIdentifier:ident];
    NSMutableDictionary<NSString *, NSDate *> *used = [NSMutableDictionary dictionary];
    for (NSString *p in profiles) {
      NSString *container = [SREnvironment containerPathForIdentifier:ident profile:p];
      used[p] = [_runs isUsed:p of:ident] ? [NSDate date]
              : [NSFileManager.defaultManager attributesOfItemAtPath:container error:nil].fileModificationDate;   // didUseContainerOf:
    }
    [apps addObject:@{ @"id": ident, @"profiles": profiles, @"lastUsed": used }];
  }
  [client finish:@{ @"apps": apps }];
}

// `skyroom profiles delete`: { id, deleted }, with the reasons as its error if it couldn't delete all of them.
- (NSDictionary *)changeProfilesRequest:(NSDictionary *)d {
  NSDictionary *err = nil;
  NSString *ident = [self identifierOf:SRString(d, @"app") error:&err];
  if (!ident) {
    return err;
  }
  if (d[@"copy"]) {
    NSDictionary *reply = [self copyProfile:SRString(d, @"copy") of:ident to:d[@"to"]];
    if (reply[@"error"]) {
      return reply;
    }
    _copiedFor = _copiedFor ?: [NSMutableDictionary dictionary];
    for (NSString *name in d[@"to"]) {
      _copiedFor[[SREnvironment containerPathForIdentifier:ident profile:name]] = d[@"while"];
    }
    return reply;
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
      return [self noProfile:pattern of:ident];
    }
  }
  NSMutableArray *deleted = [NSMutableArray array], *running = [NSMutableArray array], *problems = [NSMutableArray array];
  for (NSString *name in chosen) {
    NSString *profile = [SREnvironment normalizedProfile:name];
    NSString *path = [SREnvironment containerPathForIdentifier:ident profile:profile];
    if ([self captureNeeds:path except:[d[@"while"] intValue]] || [_runs isUsed:profile of:ident]) {
      [running addObject:name];
    } else {
      NSString *problem = [self deleteContainerOf:ident profile:profile];
      [problem ? problems : deleted addObject:problem ?: name];
    }
  }
  if (running.count) {
    [problems addObject:[NSString stringWithFormat:@"%@ is running in %@: quit it, or end its capture, first", ident, [running componentsJoinedByString:@", "]]];
  }
  NSMutableDictionary *reply = [@{ @"id": ident, @"deleted": deleted } mutableCopy];
  if (problems.count) {
    [reply addEntriesFromDictionary:SRError(@"failed", @"%@", [problems componentsJoinedByString:@"\n"])];
  }
  return reply;
}

// Deletes the disposable profiles nobody has used for SKYROOM_PROFILE_IDLE seconds (default a week, 0 = never).
- (void)deleteUnusedProfiles {
  const char *e = getenv("SKYROOM_PROFILE_IDLE");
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
            ![self captureNeeds:path except:0] && ![self->_runs isUsed:profile of:ident]) {
          [self deleteContainerOf:ident profile:profile];
        }
      }
    }
  };
  NSString *left = Trash();   // what a SkyRoom that ended didn't get to
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:left error:nil]) {
      Delete([left stringByAppendingPathComponent:name]);
    }
  });
  [NSTimer scheduledTimerWithTimeInterval:MIN(limit / 4, 10) repeats:NO block:clean];
  [NSTimer scheduledTimerWithTimeInterval:MIN(limit / 4, 3600) repeats:YES block:clean];
}

static const unsigned long long kShadersAtMost = 500 << 20;

// The caches that are kept by runtime (<build>, <build>-<hash>): those of runtimes that are gone, and shaders once they take too
// much, since Metal adds files for each app that runs at the same time. Apps keep what they have open.
- (void)deleteOldCaches {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSFileManager *fm = NSFileManager.defaultManager;
    if (!SREnvironment.installedRuntimes.count) {   // simctl didn't answer
      return;
    }
    NSString *ours = [SRRuntime runtimeAtRoot:[SREnvironment runtimeRoot]].build, *shaders = [SREnvironment shadersDirectory];
    for (NSString *cache in @[ shaders, [SREnvironment launchServicesDirectory] ]) {
      for (NSString *name in [fm contentsOfDirectoryAtPath:cache error:nil]) {
        NSString *build = [name componentsSeparatedByString:@"-"].firstObject, *path = [cache stringByAppendingPathComponent:name];
        if ([build rangeOfString:@"^[0-9]+[A-Z][0-9]+[a-z]?$" options:NSRegularExpressionSearch].location == NSNotFound) {
          continue;
        }
        unsigned long long size = 0;
        for (NSString *file in cache == shaders ? [fm contentsOfDirectoryAtPath:path error:nil] : nil) {
          size += [fm attributesOfItemAtPath:[path stringByAppendingPathComponent:file] error:nil].fileSize;
        }
        if (size > kShadersAtMost || !([build isEqualToString:ours] || [SREnvironment installedRuntimeWithBuild:build])) {
          SRDiscard(path);
        }
      }
    }
  });
}
@end
