// state.m — `simrun state`: an app's data as it is now under a name, and back (server.h, docs/determinism.md). A state is
// a directory, <data>/States/<bundle ID>/<name>, of APFS clones, which take no time and no space until something changes:
//
//   Info.plist                     savedAt, profile
//   Container/                     the app's data container: files, preferences, cookies, web data
//   <platform>/Groups/<UUID>/      the app group containers it made
//   <platform>/Keychain.plist      the keychain items it added
// The last two are apart from the container for every profile, so that a state fits all of them.
#import "server.h"
#include <sys/clonefile.h>
#include "keychain.h"
#import "running/running.h"

static NSString *const kGroups = @"Containers/Shared/AppGroup", *const kMetadata = @".com.apple.mobile_container_manager.metadata.plist";

static NSString *StatesOf(NSString *ident) {
  return [[[SREnvironment dataDirectory] stringByAppendingPathComponent:@"States"] stringByAppendingPathComponent:ident];
}

// Makes `to` a clone of `from`, which may not exist: then neither does `to`. NO, with errno, if it can't.
static BOOL Clone(NSString *from, NSString *to) {
  SRDiscard(to);
  [NSFileManager.defaultManager createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  return clonefile(from.fileSystemRepresentation, to.fileSystemRepresentation, CLONE_NOFOLLOW) == 0 || errno == ENOENT;
}

// An empty directory for a state to be put together in.
static NSString *NewState(void) {
  NSString *new = [StatesOf(@".new") stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  [NSFileManager.defaultManager createDirectoryAtPath:new withIntermediateDirectories:YES attributes:nil error:nil];
  return new;
}

static NSArray<SRPlatform> *Platforms(void) {
  return @[ SRPlatformIOS, SRPlatformWatchOS ];
}

// Who makes groups and keychain items for the app: it and its extensions. nil for a profile whose are all the app's.
static NSSet<NSString *> *MakersFor(NSString *ident, NSString *profile) {
  if ([SREnvironment normalizedProfile:profile]) {
    return nil;
  }
  NSMutableSet *makers = [NSMutableSet setWithObject:ident];
  for (SRPlatform platform in Platforms()) {
    NSString *record = [[SREnvironment deviceDataDirectoryForPlatform:platform] stringByAppendingFormat:@"/Library/SimRun/Apps/%@", ident];
    NSString *plugIns = [[NSDictionary dictionaryWithContentsOfFile:record][@"path"] stringByAppendingPathComponent:@"PlugIns"];
    for (NSString *name in plugIns ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:plugIns error:nil] : @[]) {
      NSString *info = [[plugIns stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"Info.plist"];
      [makers addObject:[NSDictionary dictionaryWithContentsOfFile:info][@"CFBundleIdentifier"] ?: ident];
    }
  }
  return makers;
}

// The app group containers of `makers` (nil: of all) in a directory of them: group identifier -> its directory's name.
static NSDictionary<NSString *, NSString *> *GroupsIn(NSString *dir, NSSet<NSString *> *makers) {
  NSMutableDictionary *found = [NSMutableDictionary dictionary];
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
    NSDictionary *m = [NSDictionary dictionaryWithContentsOfFile:[[dir stringByAppendingPathComponent:name] stringByAppendingPathComponent:kMetadata]];
    if ((!makers || [makers containsObject:m[@"MCMMetadataCreator"] ?: @""]) && [m[@"MCMMetadataIdentifier"] isKindOfClass:NSString.class]) {
      found[m[@"MCMMetadataIdentifier"]] = name;
    }
  }
  return found;
}

static NSString *Save(NSString *ident, NSString *profile, NSString *to) {
  if (!Clone([SREnvironment containerPathForIdentifier:ident profile:profile], [to stringByAppendingPathComponent:@"Container"])) {
    return [NSString stringWithFormat:@"Can't clone the app's container: %s", strerror(errno)];
  }
  SRDiscard([to stringByAppendingPathComponent:@"Container/Library/SimRun/Shared"]);
  NSSet *makers = MakersFor(ident, profile);
  for (SRPlatform platform in Platforms()) {
    NSString *shared = [SREnvironment sharedDirectoryForIdentifier:ident profile:profile platform:platform];
    NSString *part = [to stringByAppendingPathComponent:platform];
    [NSFileManager.defaultManager createDirectoryAtPath:part withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *groups = [shared stringByAppendingPathComponent:kGroups];
    for (NSString *name in GroupsIn(groups, makers).allValues) {
      if (!Clone([groups stringByAppendingPathComponent:name], [[part stringByAppendingPathComponent:@"Groups"] stringByAppendingPathComponent:name])) {
        return [NSString stringWithFormat:@"Can't clone an app group's container: %s", strerror(errno)];
      }
    }
    __block NSArray *items = nil;
    BOOL read = srkc_transact([shared stringByAppendingPathComponent:@SRKC_FILE], NO, ^BOOL(NSMutableArray<NSMutableDictionary *> *all) {
      items = makers ? [all filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"creator IN %@", makers]] : all;
      return NO;
    });
    NSData *d = read ? [NSPropertyListSerialization dataWithPropertyList:items format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] : nil;
    NSString *file = [part stringByAppendingPathComponent:@"Keychain.plist"];
    if (![d writeToFile:file atomically:NO] || chmod(file.fileSystemRepresentation, 0600)) {
      return @"Can't save the app's keychain items";
    }
  }
  return nil;
}

// The same from a simulator, whose keychain can't be read.
static NSString *Import(NSString *ident, NSString *simulator, NSString *to) {
  NSDictionary<NSString *, NSString *> *groups = nil;
  NSError *e = nil;
  NSString *data = SRSimulatorContainer(simulator, ident, &groups, &e), *container = [to stringByAppendingPathComponent:@"Container"];
  if (!data) {
    return [NSString stringWithFormat:@"Can't find %@ in simulator %@: %@", ident, simulator, e.localizedDescription];
  }
  if (!Clone(data, container)) {
    return [NSString stringWithFormat:@"Can't clone the app's container: %s", strerror(errno)];
  }
  [NSFileManager.defaultManager removeItemAtPath:[container stringByAppendingPathComponent:kMetadata] error:nil];
  for (NSString *path in groups.allValues) {
    NSString *copy = [[[to stringByAppendingPathComponent:SRPlatformIOS] stringByAppendingPathComponent:@"Groups"] stringByAppendingPathComponent:path.lastPathComponent];
    NSString *file = [copy stringByAppendingPathComponent:kMetadata];
    if (!Clone(path, copy)) {
      return [NSString stringWithFormat:@"Can't clone an app group's container: %s", strerror(errno)];
    }
    NSMutableDictionary *metadata = [NSMutableDictionary dictionaryWithContentsOfFile:file];
    metadata[@"MCMMetadataCreator"] = ident;   // there it is installd
    [metadata writeToFile:file atomically:NO];
  }
  return nil;
}

static NSString *Restore(NSString *ident, NSString *profile, NSString *from) {
  if (!Clone([from stringByAppendingPathComponent:@"Container"], [SREnvironment containerPathForIdentifier:ident profile:profile])) {
    return [NSString stringWithFormat:@"Can't clone the saved container: %s", strerror(errno)];
  }
  // cfprefsd takes a domain a container lacks from here
  [NSFileManager.defaultManager removeItemAtPath:[[SREnvironment dataDirectory] stringByAppendingFormat:@"/Library/Preferences/%@.plist", ident] error:nil];
  NSSet *makers = MakersFor(ident, profile);
  for (SRPlatform platform in Platforms()) {
    NSString *part = [from stringByAppendingPathComponent:platform], *savedGroups = [part stringByAppendingPathComponent:@"Groups"];
    NSString *shared = [SREnvironment sharedDirectoryForIdentifier:ident profile:profile platform:platform];
    NSString *groups = [shared stringByAppendingPathComponent:kGroups];
    NSDictionary *now = GroupsIn(groups, nil), *saved = GroupsIn(savedGroups, nil);
    for (NSString *group in [[NSSet setWithArray:GroupsIn(groups, makers).allKeys] setByAddingObjectsFromArray:saved.allKeys]) {
      // in a named profile it is called like the group; containermanagerd knows a group by its directory's name, so one
      // that is there keeps it
      NSString *at = [groups stringByAppendingPathComponent:makers ? now[group] ?: NSUUID.UUID.UUIDString : group];
      if (saved[group]) {
        if (!Clone([savedGroups stringByAppendingPathComponent:saved[group]], at)) {
          return [NSString stringWithFormat:@"Can't clone app group %@: %s", group, strerror(errno)];
        }
        continue;
      }
      for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:at error:nil]) {   // made since
        if (![file isEqualToString:kMetadata]) {
          SRDiscard([at stringByAppendingPathComponent:file]);
        }
      }
    }
    NSArray *items = [NSArray arrayWithContentsOfFile:[part stringByAppendingPathComponent:@"Keychain.plist"]] ?: @[];
    BOOL written = srkc_transact([shared stringByAppendingPathComponent:@SRKC_FILE], YES, ^BOOL(NSMutableArray<NSMutableDictionary *> *all) {
      NSArray *mine = [all filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"creator IN %@ OR uuid IN %@", makers ?: NSSet.set, [items valueForKey:@"uuid"]]];
      if (!mine.count && !items.count) {
        return NO;
      }
      [all removeObjectsInArray:mine];
      [all addObjectsFromArray:items];
      return YES;
    });
    if (!written) {
      return @"Can't write the keychain";
    }
  }
  return nil;
}

@implementation SRServer (State)

- (NSArray<SRRequest *> *)launchesOf:(NSString *)ident profile:(NSString *)profile {
  NSMutableArray *found = [NSMutableArray array];
  for (SRRequest *r in [[_active arrayByAddingObjectsFromArray:_pending] arrayByAddingObjectsFromArray:_preparing]) {
    if (SameProfile(r.profile, profile) && [r.identifier isEqualToString:ident]) {
      [found addObject:r];
    }
  }
  return found;
}

// The apps that ran here (app/system/installed.m) and are called `name`.
static NSArray<NSString *> *Called(NSString *name) {
  NSMutableOrderedSet<NSString *> *found = [NSMutableOrderedSet orderedSet];
  for (SRPlatform platform in Platforms()) {
    NSString *apps = [[SREnvironment deviceDataDirectoryForPlatform:platform] stringByAppendingPathComponent:@"Library/SimRun/Apps"];
    for (NSString *ident in [NSFileManager.defaultManager contentsOfDirectoryAtPath:apps error:nil]) {
      NSString *path = [NSDictionary dictionaryWithContentsOfFile:[apps stringByAppendingPathComponent:ident]][@"path"];
      NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
      NSArray *names = @[ ident, info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"", info[@"CFBundleExecutable"] ?: @"",
                          path.lastPathComponent.stringByDeletingPathExtension ?: @"" ];
      if ([names indexOfObjectPassingTest:^BOOL(NSString *n, NSUInteger i, BOOL *stop) {
        return [n caseInsensitiveCompare:name] == NSOrderedSame;
      }] != NSNotFound) {
        [found addObject:ident];
      }
    }
  }
  return [found.array sortedArrayUsingSelector:@selector(compare:)];
}

// The app that is at a path, that a running one or one that ran is called, or that has data under this bundle ID.
- (NSString *)identifierOf:(NSString *)app error:(NSDictionary **)err {
  if (app.absolutePath && [NSFileManager.defaultManager fileExistsAtPath:app]) {
    BOOL bundle = [app.pathExtension isEqual:@"app"];
    return [SREnvironment containerIdentifierForExecutable:bundle ? [SRAppInfo infoWithPath:app].executablePath : app];
  }
  for (SRRequest *r in [[self runningInstances] arrayByAddingObjectsFromArray:_ended]) {
    if ([self instanceMatching:app profile:nil among:@[ r ] error:nil]) {
      return r.identifier;
    }
  }
  BOOL (^known)(NSString *) = ^(NSString *ident) {
    return (BOOL)([SREnvironment.containerIdentifiers containsObject:ident] || [NSFileManager.defaultManager fileExistsAtPath:StatesOf(ident)]);
  };
  if (app && known(app)) {
    return app;
  }
  NSArray<NSString *> *called = [Called(app ?: @"") filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *ident, id bindings) {
    return known(ident);
  }]];
  if (called.count == 1) {
    return called[0];
  }
  *err = called.count ? SRError(@"ambiguous_app", @"\"%@\" is several apps: %@. Give a bundle ID", app, [called componentsJoinedByString:@", "])
                      : SRError(@"no_such_app", @"No app \"%@\" has any data here: give its bundle ID (simrun profiles lists them), its .app or its name", app);
  return nil;
}

// The app a request names, and the profile it means: that of the one instance there is, unless the request says.
- (NSString *)identifierFor:(NSDictionary *)d profile:(NSString **)profile error:(NSDictionary **)err {
  NSString *app = SRString(d, @"app") ?: SRString(d, @"instance"), *given = SRString(d, @"profile");
  *profile = [SREnvironment normalizedProfile:given];
  if (!given && !app.absolutePath) {
    NSDictionary *none = nil;
    SRRequest *r = [self instanceMatching:app profile:nil among:[self runningInstances] error:&none];
    if (!r && [none[@"code"] isEqual:@"ambiguous_app"]) {
      *err = none;
      return nil;
    }
    *profile = (r ?: [self endedInstanceMatching:app profile:nil]).profile;
  }
  return [self identifierOf:app error:err];
}

- (NSDictionary *)describeState:(NSString *)name of:(NSString *)ident {
  NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[[StatesOf(ident) stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"Info.plist"]];
  return info ? @{ @"id": ident, @"name": name, @"savedAt": info[@"savedAt"] ?: NSDate.distantPast, @"profile": info[@"profile"] ?: @"default" } : nil;
}

- (NSDictionary *)listStatesOf:(NSString *)only {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSMutableArray *states = [NSMutableArray array];
  for (NSString *ident in only ? @[ only ] : [[fm contentsOfDirectoryAtPath:StatesOf(@"") error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
    if ([ident hasPrefix:@"."]) {   // .new, .trash
      continue;
    }
    for (NSString *name in [[fm contentsOfDirectoryAtPath:StatesOf(ident) error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
      NSDictionary *state = [self describeState:name of:ident];
      if (state) {
        [states addObject:state];
      }
    }
  }
  return @{ @"states": states };
}

- (NSDictionary *)saveState:(NSString *)name of:(NSString *)ident profile:(NSString *)profile {
  if (![NSFileManager.defaultManager fileExistsAtPath:[SREnvironment containerPathForIdentifier:ident profile:profile]]) {
    return SRError(@"failed", @"%@ has no data in profile %@", ident, profile ?: @"default");
  }
  // An app that runs stands still meanwhile, so its files fit together as they would after a crash. Its preferences are
  // with cfprefsd, which writes them when it ends; simns starts it again when it is needed (docs/simns.md).
  NSArray<SRRequest *> *running = [self launchesOf:ident profile:profile];
  for (SRRequest *r in running) {
    if (r.session.pid > 0 && !r.session.suspended) {
      kill(r.session.pid, SIGSTOP);
    }
  }
  [self stopSimDaemonsNamed:@"cfprefsd"];
  NSString *new = NewState(), *problem = Save(ident, profile, new);
  for (SRRequest *r in running) {
    if (r.session.pid > 0 && !r.session.suspended) {
      kill(r.session.pid, SIGCONT);
    }
  }
  return [self keep:new problem:problem as:name of:ident profile:profile];
}

- (NSDictionary *)keep:(NSString *)new problem:(NSString *)problem as:(NSString *)name of:(NSString *)ident profile:(NSString *)profile {
  if (!problem) {
    NSString *path = [StatesOf(ident) stringByAppendingPathComponent:name];
    [@{ @"savedAt": NSDate.date, @"profile": profile ?: @"default" } writeToFile:[new stringByAppendingPathComponent:@"Info.plist"] atomically:NO];
    [NSFileManager.defaultManager createDirectoryAtPath:StatesOf(ident) withIntermediateDirectories:YES attributes:nil error:nil];
    SRDiscard(path);
    problem = rename(new.fileSystemRepresentation, path.fileSystemRepresentation) ? @(strerror(errno)) : nil;
  }
  if (problem) {
    SRDiscard(new);
  }
  return problem ? SRError(@"failed", @"%@", problem) : [self describeState:name of:ident];
}

// New profiles with the data of another, for `simrun capture -p`.
- (NSDictionary *)copyProfile:(NSString *)profile of:(NSString *)ident to:(NSArray<NSString *> *)names {
  if (access([SREnvironment containerPathForIdentifier:ident profile:profile].fileSystemRepresentation, F_OK)) {
    return SRError(@"failed", @"%@ has no profile \"%@\"", ident, profile);
  }
  [self stopSimDaemonsNamed:@"cfprefsd"];   // it writes what it holds
  NSString *state = NewState(), *problem = Save(ident, profile, state);
  for (NSString *name in names) {
    NSString *to = [SREnvironment containerPathForIdentifier:ident profile:name];
    problem = problem ?: access(to.fileSystemRepresentation, F_OK) ? Restore(ident, name, state) : [name stringByAppendingString:@" exists"];
    if (problem) {
      break;
    }
    SRSetDisposable(to, YES);
  }
  SRDiscard(state);
  return problem ? SRError(@"failed", @"Can't copy profile %@: %@", profile, problem) : @{ @"id": ident };
}

- (void)stateRequest:(NSDictionary *)d client:(SRClient *)client {
  NSString *what = SRString(d, @"do"), *name = SRString(d, @"name"), *profile = nil;
  NSDictionary *err = nil;
  if ([what isEqual:@"list"] && !d[@"app"]) {
    [client finish:[self listStatesOf:nil]];
    return;
  }
  NSString *problem = [SREnvironment problemWithProfileName:SRString(d, @"profile")];
  if (problem) {
    [client finish:SRError(@"usage", @"%@", problem)];
    return;
  }
  NSString *simulator = [what isEqual:@"import"] ? SRString(d, @"simulator") : nil;
  NSString *ident = [self identifierFor:d profile:&profile error:&err];
  if (!ident && simulator && ![SRString(d, @"app") containsString:@"/"] && ![SRString(d, @"app") hasPrefix:@"."]) {
    ident = SRString(d, @"app");   // a bundle ID the simulator knows
  }
  if (!ident) {
    [client finish:err];
    return;
  }
  if ([what isEqual:@"list"]) {
    [client finish:[self listStatesOf:ident]];
    return;
  }
  if (!name || [SREnvironment problemWithProfileName:name]) {   // as with a profile, it names a directory
    [client finish:SRError(@"usage", @"Invalid name for a state: use up to 64 letters, digits, spaces, '.', '_' and '-', not starting with '.' or a space")];
    return;
  }
  if (simulator) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSString *new = NewState(), *problem = Import(ident, simulator, new);
      dispatch_async(dispatch_get_main_queue(), ^{
        [client finish:[self keep:new problem:problem as:name of:ident profile:nil]];
      });
    });
    return;
  }
  if ([what isEqual:@"save"]) {
    [client finish:[self saveState:name of:ident profile:profile]];
    return;
  }
  NSDictionary *state = [self describeState:name of:ident];
  if (!state) {
    [client finish:SRError(@"no_such_state", @"%@ has no state \"%@\" (simrun state list shows them)", ident, name)];
    return;
  }
  NSString *path = [StatesOf(ident) stringByAppendingPathComponent:name];
  if ([what isEqual:@"delete"]) {
    SRDiscard(path);
    [client finish:state];
    return;
  }
  // A running app would go on with the data it has in memory, and write it.
  dispatch_group_t gone = dispatch_group_create();
  for (SRRequest *r in [self launchesOf:ident profile:profile]) {
    if (r.session.pid <= 0) {
      [client finish:SRError(@"failed", @"%@ is still launching", r.title)];
      return;
    }
    dispatch_group_enter(gone);
    [r afterExit:^{
      dispatch_group_leave(gone);
    }];
    [r.session terminate];
  }
  dispatch_group_notify(gone, dispatch_get_main_queue(), ^{
    [self stopSimDaemonsNamed:@"cfprefsd"];   // it has the app's preferences in memory
    NSString *container = [SREnvironment containerPathForIdentifier:ident profile:profile];
    BOOL disposable = access(container.fileSystemRepresentation, F_OK) || SRIsDisposable(container);
    NSString *why = Restore(ident, profile, path);
    SRSetDisposable(container, disposable);
    LOG(@"restored state %@ of %@ in profile %@%@", name, ident, profile ?: @"default", why ? [@": " stringByAppendingString:why] : @"");
    NSMutableDictionary *reply = [state mutableCopy];
    reply[@"profile"] = profile ?: @"default";
    [client finish:why ? SRError(@"failed", @"%@", why) : reply];
  });
}
@end
